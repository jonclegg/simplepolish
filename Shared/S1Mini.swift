import CryptoKit
import Foundation
import NaturalLanguage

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
    ///
    /// `layout` says who decides the paragraphs: `.makeParagraphs` for dictation,
    /// which arrives as one run of words; `.keepTheWriters` for typed text, where
    /// each paragraph is cleaned on its own, every break the writer made stays,
    /// and only a long paragraph or a change of topic gets another.
    @MainActor
    static func clean(_ text: String, layout: Layout) async throws -> String {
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
                let cleaned: String
                switch layout {
                case .makeParagraphs:
                    cleaned = Paragraphs.split(try cleanPieces(of: core, runner: runner).joined(separator: "\n\n"),
                                                maximumSentences: Paragraphs.dictationMaximumSentences)
                case .keepTheWriters:
                    // Each line is cleaned alone and its answer kept on one line, so the
                    // model can't merge the writer's paragraphs or break them mid-thought.
                    // Only a long paragraph or a change of topic gets a new break.
                    var cleanedBlocks: [(text: String, isBreak: Bool)] = []
                    for block in blocks(of: core) {
                        guard !block.isBreak else {
                            cleanedBlocks.append(block)
                            continue
                        }
                        // The line's own indent and trailing spaces stay, as for the whole text.
                        let line = block.text.trimmingCharacters(in: .whitespaces)
                        let answer = line.isEmpty ? "" : Paragraphs.split(
                            try cleanPieces(of: line, runner: runner)
                                .map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }
                                .joined(separator: " "),
                            maximumSentences: Paragraphs.typedMaximumSentences)
                        if !answer.isEmpty, let lineRange = block.text.range(of: line) {
                            cleanedBlocks.append((block.text[..<lineRange.lowerBound] + answer + block.text[lineRange.upperBound...], false))
                        } else {
                            cleanedBlocks.append(("", false))
                        }
                    }
                    cleaned = joinDroppingEmptyLines(cleanedBlocks)
                }
                EventLog.write(String(format: "cleanup done out=%d total=%.2fs", cleaned.count, Date().timeIntervalSince(started)))
                // S1-mini answers nothing when the input was only filler.
                guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
                return leading + cleaned + trailing
            } catch {
                EventLog.write("cleanup failed \(error.localizedDescription)")
                throw error
            }
        }
        running = work
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    enum Layout {
        /// The model and `Paragraphs` decide where paragraphs go.
        case makeParagraphs
        /// Every line break in the text stays; a long paragraph may get another.
        case keepTheWriters
    }

    /// Splits text into its lines and the runs of line breaks between them, in
    /// order, so joining every block's text gives back the original.
    nonisolated static func blocks(of text: String) -> [(text: String, isBreak: Bool)] {
        var blocks: [(text: String, isBreak: Bool)] = []
        for character in text {
            let isBreak = character.isNewline
            if let last = blocks.last, last.isBreak == isBreak {
                blocks[blocks.count - 1].text.append(character)
            } else {
                blocks.append((String(character), isBreak))
            }
        }
        return blocks
    }

    /// Joins cleaned blocks. A line the model emptied (only filler) goes, and the
    /// breaks on either side of it become one, the longer of the two, so it leaves
    /// no blank line behind; breaks left at either end go too.
    nonisolated static func joinDroppingEmptyLines(_ blocks: [(text: String, isBreak: Bool)]) -> String {
        var kept: [(text: String, isBreak: Bool)] = []
        for block in blocks where block.isBreak || !block.text.isEmpty {
            if block.isBreak, let last = kept.last, last.isBreak {
                if block.text.count > last.text.count { kept[kept.count - 1] = block }
            } else {
                kept.append(block)
            }
        }
        while kept.first?.isBreak == true { kept.removeFirst() }
        while kept.last?.isBreak == true { kept.removeLast() }
        return kept.map(\.text).joined()
    }

    /// Cleans text in pieces, each with its own small context, so long text neither
    /// overflows the model nor the keyboard's memory. Returns each piece's answer;
    /// a piece that was only filler gives none.
    nonisolated private static func cleanPieces(of text: String, runner: LlamaRunner) throws -> [String] {
        var cleanedPieces: [String] = []
        for piece in try pieces(of: text, runner: runner) {
            try Task.checkCancellation()
            // A cleanup is about as long as what it cleans; a quarter more covers added punctuation.
            let cleanedPiece = try runner.complete(prompt(for: piece.text), answerTokens: piece.tokens + piece.tokens / 4 + 64)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedPiece.isEmpty { cleanedPieces.append(cleanedPiece) }
        }
        return cleanedPieces
    }

    /// The most tokens of text the model cleans in one go. With its answer and the
    /// prompt that's a context of about 1,300 tokens, well inside the model's 2,048.
    static let maximumPieceTokens = 500

    /// Splits text into pieces of whole sentences, each at most `maximumPieceTokens`.
    /// A sentence longer than that (dictation can run on without a full stop) is split
    /// after its commas, and a part still too long between words.
    nonisolated static func pieces(of text: String, runner: LlamaRunner) throws -> [(text: String, tokens: Int)] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var units: [(text: String, tokens: Int)] = []
        for range in tokenizer.tokens(for: text.startIndex..<text.endIndex) {
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { continue }
            let tokens = try runner.tokenCount(sentence)
            guard tokens > maximumPieceTokens else {
                units.append((sentence, tokens))
                continue
            }
            for clause in sentence.split(separator: ", ", omittingEmptySubsequences: true).map(String.init) {
                let last = sentence.hasSuffix(clause)
                let part = last ? clause : clause + ","
                let partTokens = try runner.tokenCount(part)
                guard partTokens > maximumPieceTokens else {
                    units.append((part, partTokens))
                    continue
                }
                for word in part.split(separator: " ") {
                    units.append((String(word), try runner.tokenCount(" " + word)))
                }
            }
        }
        var pieces: [(text: String, tokens: Int)] = []
        for unit in units {
            if let last = pieces.last, last.tokens + unit.tokens + 1 <= maximumPieceTokens {
                pieces[pieces.count - 1] = (last.text + " " + unit.text, last.tokens + unit.tokens + 1)
            } else {
                pieces.append(unit)
            }
        }
        return pieces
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
