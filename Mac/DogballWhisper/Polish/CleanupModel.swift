import CryptoKit
import Foundation
import Observation
import os

/// Qwen3.5-2B (Q4_K_M): the on-device cleanup model shared with the iPhone app.
/// It runs on this Mac through llama.cpp and is the app's only cleanup engine,
/// so no dictated or selected text ever leaves the machine.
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

    static var isInstalled: Bool {
        (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int) == file.size
    }

    static func removeSupersededFiles() {
        for oldFileName in CleanupPrompt.supersededFileNames {
            try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(oldFileName))
        }
    }

    /// The words are shared with the iPhone app; see `CleanupPrompt`.
    static func prompt(for text: String) -> [LlamaRunner.Segment] {
        [
            .init(text: CleanupPrompt.before, special: true),
            .init(text: text, special: false),
            .init(text: CleanupPrompt.after, special: true),
        ]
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
        let raw = try await runner.complete(CleanupModel.prompt(for: trimmed))
        let cleaned = CleanupPrompt.cleanOutput(raw, input: trimmed)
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
        let raw = try await runner.complete(CleanupModel.prompt(for: trimmed)) { partial in
            onText(CleanupPrompt.cleanStreamingOutput(partial))
        }
        let fixed = CleanupPrompt.cleanOutput(raw, input: trimmed)
        guard !fixed.isEmpty else { throw FixError.emptyResponse }
        return fixed
    }

    /// Loads and warms the model ahead of the first dictation or fix, so the
    /// first one is as fast as the rest.
    func prewarm() async {
        do {
            _ = try await loader.runner()
        } catch {
            Diagnostics.log("cleanup: prewarm failed: \(Diagnostics.describe(error))")
        }
    }

    func unload() async { await loader.unload() }

    /// Loads the model at most once, shared by every caller that asks while
    /// it is loading. The load itself runs detached, so a dictation that gives
    /// up waiting (its cleanup timed out) does not abandon a load the next
    /// dictation will want.
    private actor Loader {
        private var loaded: LlamaRunner?
        private var loading: Task<LlamaRunner, Error>?

        func runner() async throws -> LlamaRunner {
            if let loaded { return loaded }
            if let loading { return try await loading.value }
            guard CleanupModel.isInstalled else { throw CleanupError.notInstalled }
            let path = CleanupModel.localURL.path
            let task = Task.detached(priority: .userInitiated) {
                let runner = try LlamaRunner(modelPath: path)
                // The first generation also compiles llama.cpp's Metal
                // kernels, about a second on its own. Paying that here keeps
                // it out of the first real dictation.
                _ = try await runner.complete(CleanupModel.prompt(for: "um hello"))
                return runner
            }
            loading = task
            defer { loading = nil }
            let runner = try await task.value
            loaded = runner
            return runner
        }

        func unload() { loaded = nil }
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
        do {
            try await ModelMirror.downloadFile(
                CleanupModel.file, from: CleanupModel.remoteURL, to: CleanupModel.localURL,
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
            let digest = try await Task.detached { try CleanupModel.fileSHA256(at: CleanupModel.localURL) }.value
            guard digest == CleanupModel.sha256 else {
                try? FileManager.default.removeItem(at: CleanupModel.localURL)
                throw CleanupError.checksumMismatch
            }
            CleanupModel.removeSupersededFiles()
            state = .installed
            await cleaner.prewarm()
        } catch {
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
