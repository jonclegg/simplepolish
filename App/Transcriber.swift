import FluidAudio
import Foundation

/// Speech to text with Parakeet V3, the Mac app's default speech model, through FluidAudio.
///
/// FluidAudio's own downloader lists a HuggingFace repo and can't be pointed at a
/// plain file host, so the files come from our CloudFront mirror, listed in the
/// bundled manifest, straight into the folder FluidAudio loads from. FluidAudio
/// then finds every file present and never goes to the network.
actor Transcriber {
    enum Stage: Equatable {
        case downloading(Double)
        /// Core ML compiles the model for this iPhone's Neural Engine; slow the first time.
        case preparing
    }

    private static let mirrorURL = URL(string: "https://d36t08oi3ecji2.cloudfront.net")!

    private struct Manifest: Decodable {
        struct File: Decodable {
            let path: String
            let size: Int
        }
        let prefix: String
        let totalBytes: Int
        let files: [File]
    }

    private var manager: AsrManager?
    /// Shared by every caller that asks while the model loads, so it loads once.
    private var loading: Task<AsrManager, Error>?

    /// Downloads what's missing, then loads the model.
    func prepare(onStage: @escaping @Sendable (Stage) -> Void) async throws {
        _ = try await loadedManager(onStage: onStage)
    }

    func transcribe(_ url: URL) async throws -> String {
        let manager = try await loadedManager(onStage: { _ in })
        let started = Date()
        var decoderState = try TdtDecoderState()
        let result = try await manager.transcribe(url, decoderState: &decoderState)
        EventLog.write(String(format: "transcribed %.2fs", Date().timeIntervalSince(started)))
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadedManager(onStage: @escaping @Sendable (Stage) -> Void) async throws -> AsrManager {
        if let manager { return manager }
        if let loading { return try await loading.value }
        let task = Task { try await Self.load(onStage: onStage) }
        loading = task
        defer { loading = nil }
        let manager = try await task.value
        self.manager = manager
        return manager
    }

    private static let manifest = try! JSONDecoder().decode(
        Manifest.self,
        from: Data(contentsOf: Bundle.main.url(forResource: "parakeet-manifest", withExtension: "json")!))

    /// FluidAudio's cache folder for this repo (`MLModelConfigurationUtils.defaultModelsDirectory`).
    private static var folder: URL {
        URL.applicationSupportDirectory.appendingPathComponent("FluidAudio/Models/\(manifest.prefix)", isDirectory: true)
    }

    private static var missingFiles: [Manifest.File] {
        manifest.files.filter { file in
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.path).path)[.size]) as? Int
            return size != file.size
        }
    }

    /// Whether every model file is on the phone, so a recording can start before the model has loaded.
    static var isDownloaded: Bool { missingFiles.isEmpty }

    /// The size of the whole download, for asking before it starts.
    static var byteCount: Int { manifest.totalBytes }

    private static func load(onStage: @escaping @Sendable (Stage) -> Void) async throws -> AsrManager {
        let missing = missingFiles
        if !missing.isEmpty {
            let started = Date()
            EventLog.write("speech download start files=\(missing.count)")
            var doneBytes = manifest.totalBytes - missing.reduce(0) { $0 + $1.size }
            onStage(.downloading(Double(doneBytes) / Double(manifest.totalBytes)))
            for file in missing {
                let base = doneBytes
                try await FileDownload.fetch(
                    mirrorURL.appendingPathComponent(manifest.prefix).appendingPathComponent(file.path),
                    expectedBytes: file.size, to: folder.appendingPathComponent(file.path),
                    onBytes: { onStage(.downloading(Double(base + $0) / Double(manifest.totalBytes))) })
                doneBytes += file.size
            }
            EventLog.write(String(format: "speech download done %.1fs", Date().timeIntervalSince(started)))
        }
        onStage(.preparing)
        let started = Date()
        EventLog.write("speech load start")
        let models = try await AsrModels.downloadAndLoad()
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        EventLog.write(String(format: "speech load done %.1fs", Date().timeIntervalSince(started)))
        return manager
    }
}
