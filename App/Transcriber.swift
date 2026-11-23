import FluidAudio
import Foundation

/// Speech to text with Parakeet V3, the Mac app's default speech model, through FluidAudio.
///
/// FluidAudio's own downloader lists a HuggingFace repo and can't be pointed at a
/// plain file host, so the files come from our CloudFront mirror, listed in the
/// bundled manifest, straight into the folder FluidAudio loads from. FluidAudio
/// then finds every file present and never goes to the network.
actor Transcriber {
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

    /// Downloads what's missing, then loads the model. `onProgress` hears the download's fraction done.
    func prepare(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        guard manager == nil else { return }
        let manifest = try JSONDecoder().decode(
            Manifest.self,
            from: Data(contentsOf: Bundle.main.url(forResource: "parakeet-manifest", withExtension: "json")!))
        // FluidAudio's cache folder for this repo (`MLModelConfigurationUtils.defaultModelsDirectory`).
        let folder = URL.applicationSupportDirectory
            .appendingPathComponent("FluidAudio/Models/\(manifest.prefix)", isDirectory: true)
        var doneBytes = 0
        for file in manifest.files {
            let destination = folder.appendingPathComponent(file.path)
            let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size]) as? Int
            if size != file.size {
                let base = doneBytes
                try await FileDownload.fetch(
                    Self.mirrorURL.appendingPathComponent(manifest.prefix).appendingPathComponent(file.path),
                    expectedBytes: file.size, to: destination,
                    onBytes: { onProgress(Double(base + $0) / Double(manifest.totalBytes)) })
            }
            doneBytes += file.size
            onProgress(Double(doneBytes) / Double(manifest.totalBytes))
        }
        let models = try await AsrModels.downloadAndLoad()
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.manager = manager
    }

    func transcribe(_ url: URL) async throws -> String {
        guard let manager else { throw TranscriberError.notReady }
        var decoderState = try TdtDecoderState()
        let result = try await manager.transcribe(url, decoderState: &decoderState)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum TranscriberError: LocalizedError {
    case notReady

    var errorDescription: String? { "The speech model isn't loaded yet." }
}
