import CryptoKit
import Foundation
import Observation
import os

/// SimplePolish 4B (fine-tuned Gemma-3-4B-it, Q4_K_M, 2.49 GB): the on-device cleanup model
/// for the Mac app. It shares its prompt, spell-checker hints, and output guards
/// with the iPhone app's 88.5 MB SimplePolish 120M model via `CleanupPrompt`, and
/// runs locally through llama.cpp so no text ever leaves the machine.
enum CleanupModel {
    static let displayName = CleanupPrompt.displayName
    static let sizeLabel = CleanupPrompt.sizeLabel
    static let file = ModelMirror.Manifest.File(path: CleanupPrompt.fileName, size: CleanupPrompt.byteCount)
    static let sha256 = CleanupPrompt.sha256
    static let remoteURL = CleanupPrompt.remoteURL

    static var directoryURL: URL {
        ModelCatalog.whisperDownloadBase.appendingPathComponent("cleanup", isDirectory: true)
    }

    static var localURL: URL {
        directoryURL.appendingPathComponent(file.path)
    }

    static var stagingURL: URL {
        localURL.appendingPathExtension("unverified")
    }

    static var isInstalled: Bool {
        (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int) == file.size
    }

    static func removeSupersededFiles() {
        for oldFileName in CleanupPrompt.supersededFileNames {
            try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(oldFileName))
        }
        try? FileManager.default.removeItem(at: stagingURL)
        try? FileManager.default.removeItem(at: stagingURL.appendingPathExtension("partial"))
    }

    /// The prompt framing and spell-checker hints are shared with the iPhone app; see `CleanupPrompt`.
    static func prompt(for text: String, hints: String = "") -> (segments: [LlamaRunner.Segment], tag: String) {
        let built = CleanupPrompt.promptSegments(for: text, hints: hints)
        return (
            built.segments.map {
                LlamaRunner.Segment(
                    text: $0.text,
                    special: $0.special,
                    countsTowardAnswerBudget: $0.countsTowardAnswerBudget
                )
            },
            built.tag
        )
    }

    static func fileSHA256(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum CleanupError: LocalizedError, Equatable {
    case notInstalled
    case checksumMismatch
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "Download \(CleanupModel.displayName) in Settings > Cleanup."
        case .checksumMismatch:
            return "The downloaded model did not match its checksum and was deleted. Try again."
        case .emptyResponse:
            return "The cleanup model returned nothing."
        }
    }
}

/// The on-device cleaner, for dictation and for ⌘⇧1. Both paths share
/// `CleanupPrompt` with the iPhone keyboard.
final class LocalCleaner: TextCleaning, TextFixing {
    private let loader = Loader()

    func clean(_ text: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !CleanupPrompt.isPureFiller(trimmed) else {
            throw CleanupError.emptyResponse
        }
        let runner = try await loader.runner()
        let hints = await MainActor.run { CleanupPrompt.spellHints(for: trimmed) }
        let builtPrompt = CleanupModel.prompt(for: trimmed, hints: hints)
        let raw = try await runner.complete(builtPrompt.segments)
        let cleaned = CleanupPrompt.cleanOutput(raw, input: trimmed, tag: builtPrompt.tag)
        guard !cleaned.isEmpty else { throw CleanupError.emptyResponse }
        return cleaned
    }

    /// The same cleanup, run over text selected for ⌘⇧1, reporting the
    /// answer so far as it is written so the fix dialog can show it.
    func fix(_ text: String, onText: @escaping @Sendable (String) -> Void) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !CleanupPrompt.isPureFiller(trimmed) else {
            throw FixError.emptyResponse
        }
        let runner = try await loader.runner()
        let hints = await MainActor.run { CleanupPrompt.spellHints(for: trimmed) }
        let builtPrompt = CleanupModel.prompt(for: trimmed, hints: hints)
        let tag = builtPrompt.tag
        let raw = try await runner.complete(builtPrompt.segments) { partial in
            onText(CleanupPrompt.cleanStreamingOutput(partial, input: trimmed, tag: tag))
        }
        let fixed = CleanupPrompt.cleanOutput(raw, input: trimmed, tag: tag)
        guard !fixed.isEmpty else { throw FixError.emptyResponse }
        return fixed
    }

    /// Loads and warms the model ahead of the first dictation or fix, so the
    /// first one is as fast as the rest.
    func prewarm() async {
        do {
            _ = try await loader.runner()
        } catch is CancellationError {
            return
        } catch {
            Diagnostics.log("cleanup: prewarm failed: \(Diagnostics.describe(error))")
        }
    }

    func unload() async { await loader.unload() }

    /// Loads the model at most once, shared by every caller that asks while
    /// it is loading. The load itself runs detached, so a dictation that gives
    /// up waiting (its cleanup timed out) does not abandon a load the next
    /// dictation will want. `unload()` bumps the generation, cancels any load
    /// in flight, and waits for it to settle so Delete or Quit can never leave
    /// a live Metal context behind.
    private actor Loader {
        private var loaded: LlamaRunner?
        private var loading: Task<LlamaRunner, Error>?
        private var generation: UInt64 = 0

        func runner() async throws -> LlamaRunner {
            if let loaded { return loaded }
            if let loading { return try await loading.value }
            guard CleanupModel.isInstalled else { throw CleanupError.notInstalled }
            let startGeneration = generation
            let path = CleanupModel.localURL.path
            let task = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let runner = try LlamaRunner(modelPath: path)
                try Task.checkCancellation()
                // The first generation also compiles llama.cpp's Metal
                // kernels, about a second on its own. Paying that here keeps
                // it out of the first real dictation.
                _ = try await runner.complete(CleanupModel.prompt(for: "um hello", hints: "").segments)
                return runner
            }
            loading = task
            defer {
                if generation == startGeneration { loading = nil }
            }
            let runner = try await task.value
            guard generation == startGeneration else {
                throw CancellationError()
            }
            loaded = runner
            return runner
        }

        func unload() async {
            generation &+= 1
            let inFlight = loading
            loading = nil
            loaded = nil
            inFlight?.cancel()
            _ = try? await inFlight?.value
        }
    }
}

/// Install state of the cleanup model file, for Settings, plus the cleaner that
/// uses it.
@MainActor
@Observable
final class CleanupModelStore {
    enum State: Equatable {
        case notInstalled
        case downloading(Double)
        case installed
    }

    private(set) var state: State = CleanupModel.isInstalled ? .installed : .notInstalled
    private(set) var lastError: String?
    let cleaner = LocalCleaner()

    func install() async {
        guard state == .notInstalled else { return }
        state = .downloading(0)
        lastError = nil
        // The downloader reports every chunk; the UI only needs a step per
        // half percent.
        let lastStep = OSAllocatedUnfairLock(initialState: -1)
        let stagingURL = CleanupModel.stagingURL
        try? FileManager.default.removeItem(at: stagingURL)
        do {
            // Download to a staging filename and move into place only after
            // SHA-256 passes, so callers never open an unverified file.
            try await ModelMirror.downloadFile(
                CleanupModel.file, from: CleanupModel.remoteURL, to: stagingURL,
                onBytes: { bytes in
                    let step = bytes * 200 / CleanupModel.file.size
                    guard lastStep.withLock({ last in
                        defer { last = step }
                        return step != last
                    }) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading = self.state else { return }
                        self.state = .downloading(Double(step) / 200)
                    }
                })
            let digest = try await Task.detached { try CleanupModel.fileSHA256(at: stagingURL) }.value
            guard digest == CleanupModel.sha256 else {
                try? FileManager.default.removeItem(at: stagingURL)
                throw CleanupError.checksumMismatch
            }
            try? FileManager.default.removeItem(at: CleanupModel.localURL)
            try FileManager.default.moveItem(at: stagingURL, to: CleanupModel.localURL)
            CleanupModel.removeSupersededFiles()
            state = .installed
            await cleaner.prewarm()
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            state = .notInstalled
            lastError = error.localizedDescription
            Diagnostics.log("cleanup: install failed: \(Diagnostics.describe(error))")
        }
    }

    func delete() async {
        await cleaner.unload()
        try? FileManager.default.removeItem(at: CleanupModel.localURL)
        CleanupModel.removeSupersededFiles()
        state = .notInstalled
    }
}
