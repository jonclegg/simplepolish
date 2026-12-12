import Foundation

enum CleanupError: LocalizedError, Equatable {
    case notInstalled
    case checksumMismatch
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .notInstalled: "Download \(CleanupModel.displayName) in Settings > Cleanup."
        case .checksumMismatch: "The downloaded model did not match its checksum and was deleted. Try again."
        case .emptyResponse: "There was nothing to keep after cleanup."
        }
    }
}

/// Dictation and selected text share a warm model. Serialize predictions even
/// across the hops to the main thread for the Mac spelling service.
actor LocalCleaner: TextCleaning, TextFixing {
    private let directory: URL
    private var loaded: EditTaggerRunner?
    private var running: Task<String, Error>?
    private var generation = 0
    private var unloading = false

    init(directory: URL = CleanupModel.bundleDirectoryURL) {
        self.directory = directory
    }

    func prewarm() throws {
        _ = try runner()
    }

    private func runner() throws -> EditTaggerRunner {
        guard !unloading else { throw CancellationError() }
        if let loaded { return loaded }
        guard CleanupModel.isInstalled(at: directory) else { throw CleanupError.notInstalled }
        let runner = try EditTaggerRunner(bundleDirectory: directory)
        loaded = runner
        return runner
    }

    func clean(_ text: String) async throws -> String {
        try await run(text, layout: .makeParagraphs)
    }

    func fix(_ text: String) async throws -> String {
        try await run(text, layout: .keepTheWriters)
    }

    private func run(_ text: String, layout: CleanupModel.Layout) async throws -> String {
        try Task.checkCancellation()
        guard !unloading else { throw CancellationError() }
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { throw CleanupError.emptyResponse }
        let previous = running
        let current = generation
        let work = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            guard current == generation else { throw CancellationError() }
            let cleaned = try await CleanupModel.cleanCore(core, layout: layout, runner: runner())
            try Task.checkCancellation()
            guard current == generation else { throw CancellationError() }
            guard !cleaned.isEmpty else { throw CleanupError.emptyResponse }
            return cleaned
        }
        running = work
        defer {
            if running == work { running = nil }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    func unload() async {
        unloading = true
        generation += 1
        loaded = nil
        running?.cancel()
        _ = await running?.result
        running = nil
        unloading = false
    }
}
