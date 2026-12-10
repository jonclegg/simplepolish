import CryptoKit
import Foundation
import NaturalLanguage

/// SimplePolish 120M (distilled, English-pruned Gemma-3, Q4_K_M, 88.5 MB): the
/// on-device cleanup model for the iPhone app and its keyboard. The iPhone app
/// downloads it into the App Group; the keyboard memory-maps it from there.
enum CleanupModel {
    static let displayName = CleanupPrompt.displayName
    static let fileName = CleanupPrompt.fileName
    static let sizeLabel = CleanupPrompt.sizeLabel
    static let byteCount = CleanupPrompt.byteCount
    static let sha256 = CleanupPrompt.sha256
    static let remoteURL = CleanupPrompt.remoteURL

    static var directoryURL: URL {
        AppGroup.container.appendingPathComponent("cleanup-model", isDirectory: true)
    }

    static var fileURL: URL {
        directoryURL.appendingPathComponent(fileName)
    }

    static var isInstalled: Bool {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) == byteCount
    }

    static func removeSupersededFiles() {
        for oldFileName in CleanupPrompt.supersededFileNames {
            try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(oldFileName))
        }
    }

    /// The prompt framing and spell-checker hints are shared with the Mac app; see `CleanupPrompt`.
    static func prompt(for text: String, hints: String = "") -> (segments: [LlamaRunner.Segment], tag: String) {
        let built = CleanupPrompt.promptSegments(for: text, hints: hints)
        return (
            built.segments.map { LlamaRunner.Segment(text: $0.text, special: $0.special) },
            built.tag
        )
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
        guard !CleanupPrompt.isPureFiller(core) else { throw Failure.empty }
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
                let cleaned = try await cleanCore(core, layout: layout, runner: runner)
                EventLog.write(String(format: "cleanup done out=%d total=%.2fs", cleaned.count, Date().timeIntervalSince(started)))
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

    private nonisolated static func cleanCore(_ core: String, layout: Layout, runner: LlamaRunner) async throws -> String {
        switch layout {
        case .makeParagraphs:
            return Paragraphs.split(
                try await cleanPieces(of: core, runner: runner).joined(separator: "\n\n"),
                maximumSentences: Paragraphs.dictationMaximumSentences)
        case .keepTheWriters:
            return try await cleanPreservingParagraphBreaks(core, runner: runner)
        }
    }

    /// Cleans multi-line text while guaranteeing the writer's own paragraph and
    /// line breaks stay intact. When the whole text fits in one piece, cleans it
    /// in a single call so later lines (like bullet items) see the earlier
    /// context and the prompt is only prefilled once; falls back to per-line
    /// cleaning if the text is longer or if the model alters the line count.
    private nonisolated static func cleanPreservingParagraphBreaks(
        _ core: String,
        runner: LlamaRunner
    ) async throws -> String {
        let originalBlocks = blocks(of: core)
        let filteredBlocks: [(text: String, isBreak: Bool)] = originalBlocks.map { block in
            guard !block.isBreak else { return block }
            let trimmed = block.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || CleanupPrompt.isPureFiller(trimmed) { return ("", false) }
            return block
        }
        let prepared = joinDroppingEmptyLines(filteredBlocks)
        guard !prepared.isEmpty else { return "" }

        let preparedBlocks = blocks(of: prepared)
        let preparedLines = preparedBlocks.filter { !$0.isBreak }
        if preparedLines.count > 1,
           let totalTokens = try? runner.tokenCount(prepared),
           totalTokens <= maximumPieceTokens {
            let answerTokens = totalTokens + totalTokens / 4 + 64
            let rawHints = await MainActor.run { CleanupPrompt.spellHints(for: prepared) }
            if let builtPrompt = try? promptFittingContext(
                for: prepared, hints: rawHints, answerTokens: answerTokens, runner: runner
            ) {
                let raw = try runner.complete(builtPrompt.segments, answerTokens: answerTokens)
                let cleaned = CleanupPrompt.cleanOutput(raw, input: prepared, tag: builtPrompt.tag)
                if let aligned = alignCleanedLines(cleaned, with: preparedBlocks) {
                    return aligned
                }
            }
        }

        // Fallback (long multi-line notes or altered line count): clean each line alone.
        var cleanedBlocks: [(text: String, isBreak: Bool)] = []
        for block in preparedBlocks {
            guard !block.isBreak else {
                cleanedBlocks.append(block)
                continue
            }
            let line = block.text.trimmingCharacters(in: .whitespaces)
            let answer = line.isEmpty ? "" : Paragraphs.split(
                try await cleanPieces(of: line, runner: runner)
                    .map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }
                    .joined(separator: " "),
                maximumSentences: Paragraphs.typedMaximumSentences)
            if !answer.isEmpty, let lineRange = block.text.range(of: line) {
                cleanedBlocks.append((block.text[..<lineRange.lowerBound] + answer + block.text[lineRange.upperBound...], false))
            } else {
                cleanedBlocks.append(("", false))
            }
        }
        return joinDroppingEmptyLines(cleanedBlocks)
    }

    /// Re-attaches the writer's exact original break separators and indentation
    /// to a whole-text cleanup when the model preserved the non-empty line count.
    nonisolated static func alignCleanedLines(
        _ cleaned: String,
        with originalBlocks: [(text: String, isBreak: Bool)]
    ) -> String? {
        let cleanedLines = blocks(of: cleaned)
            .filter { !$0.isBreak }
            .map { $0.text.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let nonEmptyOriginalLines = originalBlocks.filter {
            !$0.isBreak && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard cleanedLines.count == nonEmptyOriginalLines.count else { return nil }

        var lineIndex = 0
        var rebuilt: [(text: String, isBreak: Bool)] = []
        for block in originalBlocks {
            guard !block.isBreak else {
                rebuilt.append(block)
                continue
            }
            guard !block.text.trimmingCharacters(in: .whitespaces).isEmpty else {
                rebuilt.append(("", false))
                continue
            }
            let cleanedLine = cleanedLines[lineIndex]
            lineIndex += 1
            let leadingSpaces = String(block.text.prefix { $0.isWhitespace })
            let expanded = Paragraphs.split(cleanedLine, maximumSentences: Paragraphs.typedMaximumSentences)
            rebuilt.append((leadingSpaces + expanded, false))
        }
        return joinDroppingEmptyLines(rebuilt)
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

    /// Joins cleaned blocks. A line that was only filler goes, and the breaks on
    /// either side of it become one, the longer of the two, so it leaves no
    /// blank line behind; breaks left at either end go too.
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
    nonisolated private static func cleanPieces(of text: String, runner: LlamaRunner) async throws -> [String] {
        var cleanedPieces: [String] = []
        for piece in try pieces(of: text, runner: runner) {
            try Task.checkCancellation()
            if CleanupPrompt.isPureFiller(piece.text) { continue }
            // A cleanup is about as long as what it cleans; a quarter more covers added punctuation.
            let answerTokens = piece.tokens + piece.tokens / 4 + 64
            let rawHints = await MainActor.run { CleanupPrompt.spellHints(for: piece.text) }
            let builtPrompt = try promptFittingContext(
                for: piece.text, hints: rawHints, answerTokens: answerTokens, runner: runner
            )
            let raw = try runner.complete(builtPrompt.segments, answerTokens: answerTokens)
            let cleanedPiece = CleanupPrompt.cleanOutput(raw, input: piece.text, tag: builtPrompt.tag)
            if !cleanedPiece.isEmpty { cleanedPieces.append(cleanedPiece) }
        }
        return cleanedPieces
    }

    /// Builds a prompt that is guaranteed to fit inside `LlamaRunner.maximumContextTokens`
    /// by dropping trailing spell-checker hint lines if a typo-heavy piece would
    /// otherwise exceed the context budget.
    nonisolated private static func promptFittingContext(
        for text: String,
        hints: String,
        answerTokens: Int,
        runner: LlamaRunner
    ) throws -> (segments: [LlamaRunner.Segment], tag: String) {
        let maxPromptTokens = LlamaRunner.maximumContextTokens - answerTokens - 16
        guard maxPromptTokens > 0 else { throw LlamaRunner.Failure.tooLong }

        var hintLines = hints.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        while true {
            let candidate = prompt(for: text, hints: hintLines.joined(separator: "\n"))
            let promptTokens = try runner.tokenCount(candidate.segments)
            if promptTokens <= maxPromptTokens { return candidate }
            guard !hintLines.isEmpty else { throw LlamaRunner.Failure.tooLong }
            hintLines.removeLast()
        }
    }

    /// The most tokens of text the model cleans in one go. With Gemma-3 framing
    /// (~115 tokens), a 260-token piece, and a matching answer (389 tokens),
    /// ~240 tokens remain inside `LlamaRunner.maximumContextTokens` (1,024) for
    /// spell-checker `<hints>` (and `promptFittingContext` trims trailing hint
    /// lines if a piece ever needs more).
    static let maximumPieceTokens = 260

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
        let size = 1_048_576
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
