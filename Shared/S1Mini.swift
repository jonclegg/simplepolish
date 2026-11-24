import CryptoKit
import Foundation

/// S1-mini by Superwhisper: a 0.6B model fine-tuned for one job, turning raw
/// dictated text into clean written text. The same model the Mac app cleans with.
/// The app downloads it into the App Group; the keyboard memory-maps it from there.
enum S1Mini {
    /// Its license requires this exact name, capitalization included, wherever the model is identified.
    static let displayName = "S1-mini by Superwhisper"

    static let fileName = "s1-mini-q4_k_m.gguf"
    static let byteCount = 484_219_808
    static let sha256 = "3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634"
    /// Pinned to one commit so the file can never change under the checksum.
    static let remoteURL = URL(string:
        "https://huggingface.co/superwhisper/s1-mini-GGUF/resolve/34add00a48a2e5d24e5a4ee5405a99620a3a240c/s1-mini-q4_k_m.gguf")!

    static var fileURL: URL {
        AppGroup.container
            .appendingPathComponent("cleanup-model", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    static var isInstalled: Bool {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) == byteCount
    }

    /// The model card is explicit that this exact system prompt and a control
    /// line are the input format it was trained on; other wording can make it
    /// hallucinate. Semi-formal is its recommended default.
    static let systemPrompt = """
        You are a text normalizer for speech-to-text transcripts. The input begins \
        with a control line specifying the styling, structure, and context settings; \
        clean the transcript to match those settings and output only the cleaned text.
        """
    static let controlLine = "[Styling: semi-formal] [Structure: prose] [Context: general]"

    /// Qwen3's chat format with thinking switched off (the empty think block),
    /// which the model requires: with thinking on it returns nothing at all.
    static func prompt(for text: String) -> [LlamaRunner.Segment] {
        [
            .init(text: "<|im_start|>system\n\(systemPrompt)<|im_end|>\n<|im_start|>user\n\(controlLine)\n", special: true),
            .init(text: text, special: false),
            .init(text: "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", special: true),
        ]
    }

    enum Failure: LocalizedError {
        case notInstalled
        case empty

        var errorDescription: String? {
            switch self {
            case .notInstalled: "Open SimplePolish once so it can download its models."
            case .empty: "There was nothing to keep after cleanup."
            }
        }
    }

    /// Cleans `text` on the GPU, loading the model for this one call and freeing
    /// it after, so the keyboard only carries llama.cpp's memory while it runs.
    ///
    /// Only the text between its leading and trailing whitespace goes to the
    /// model; that whitespace comes back unchanged around the answer, so a
    /// polish never drops the line breaks that end a paragraph.
    @MainActor
    static func clean(_ text: String) async throws -> String {
        guard isInstalled else { throw Failure.notInstalled }
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let coreRange = text.range(of: core), !core.isEmpty else { throw Failure.empty }
        let leading = String(text[..<coreRange.lowerBound])
        let trailing = String(text[coreRange.upperBound...])
        // A cleanup that was given up on may still be loading the model; this one
        // waits for it to end, so the keyboard never holds two copies at once.
        let earlier = running
        // Detached so the work leaves the main actor; cancelling the caller cancels it too.
        let work = Task<String, Error>.detached(priority: .userInitiated) {
            _ = await earlier?.result
            try Task.checkCancellation()
            let started = Date()
            EventLog.write("cleanup start chars=\(core.count)")
            do {
                try warmUp(fileURL)
                EventLog.write(String(format: "file-read %.2fs", Date().timeIntervalSince(started)))
                try Task.checkCancellation()
                let runner = try LlamaRunner(modelPath: fileURL.path)
                EventLog.write(String(format: "loaded %.2fs", Date().timeIntervalSince(started)))
                try Task.checkCancellation()
                // A cleanup is about as long as what it cleans; a quarter more covers added punctuation.
                let coreTokens = try runner.tokenCount(core)
                let cleaned = try runner.complete(prompt(for: core), answerTokens: coreTokens + coreTokens / 4 + 64)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                EventLog.write(String(format: "cleanup done out=%d total=%.2fs", cleaned.count, Date().timeIntervalSince(started)))
                // S1-mini answers nothing when the input was only filler.
                guard !cleaned.isEmpty else { throw Failure.empty }
                return leading + Paragraphs.split(cleaned) + trailing
            } catch {
                EventLog.write("cleanup failed \(error.localizedDescription)")
                throw error
            }
        }
        running = work
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// The latest cleanup, which the next one waits for.
    @MainActor private static var running: Task<String, Error>?

    /// Reads the model straight through so it's in the system's file cache before
    /// llama.cpp maps it. Mapping an uncached file faults it in 16 KB at a time,
    /// which took over 10 s in the old keyboard. One reused buffer keeps memory flat.
    private static func warmUp(_ url: URL) throws {
        let file = open(url.path, O_RDONLY)
        guard file >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(file) }
        let size = 4 * 1_048_576
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
        defer { buffer.deallocate() }
        while true {
            let count = read(file, buffer, size)
            guard count >= 0 else { throw CocoaError(.fileReadUnknown) }
            if count == 0 { break }
        }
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
