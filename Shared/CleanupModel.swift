import CoreML
import CryptoKit
import Foundation
import NaturalLanguage

/// SimplePolish v6 (Single-Backbone RoBERTa-base CoreML Edit-Tagger + KL-Distilled
/// MLM + Double Metaphone/QWERTY Spelling Engine): the on-device cleanup engine for
/// the iPhone app and its keyboard.
///
/// The iPhone app downloads the single `.aar` bundle into the App Group, extracts it,
/// and compiles `SimplePolishEditTagger.mlpackage` into `SimplePolishEditTagger.mlmodelc`
/// once for this device's Neural Engine. The keyboard memory-maps `word_embeddings.fp16`
/// read-only (+0.1 MB dirty RAM) and runs the INT8 Transformer core on the Neural Engine
/// (+23 MB RAM, ~2.4 ms/pass, zero Metal GPU).
enum CleanupModel {
    static let displayName = CleanupPrompt.displayName
    static let fileName = CleanupPrompt.fileName
    static let sizeLabel = CleanupPrompt.sizeLabel
    static let byteCount = CleanupPrompt.byteCount
    static let sha256 = CleanupPrompt.sha256
    static let remoteURL = CleanupPrompt.remoteURL
    static let bundleFolderName = "simplepolish-edittagger-v6"

    static var directoryURL: URL {
        AppGroup.container.appendingPathComponent("cleanup-model", isDirectory: true)
    }

    static var bundleDirectoryURL: URL {
        directoryURL.appendingPathComponent(bundleFolderName, isDirectory: true)
    }

    static var compiledModelURL: URL {
        bundleDirectoryURL.appendingPathComponent("SimplePolishEditTagger.mlmodelc", isDirectory: true)
    }

    static var isInstalled: Bool {
        let fm = FileManager.default
        let required = [
            "SimplePolishEditTagger.mlmodelc",
            "word_embeddings.fp16",
            "position_embeddings.fp16",
            "token_type_zero.fp16",
            "mlm_decoder_bias.fp32",
            "vocab.json",
            "merges.txt",
            "edit_tags.json",
            "lexicon.tsv",
        ]
        return required.allSatisfy {
            fm.fileExists(atPath: bundleDirectoryURL.appendingPathComponent($0).path)
        }
    }

    static func removeSupersededFiles() {
        let fm = FileManager.default
        for oldFileName in CleanupPrompt.supersededFileNames {
            try? fm.removeItem(at: directoryURL.appendingPathComponent(oldFileName))
        }
    }

    /// Extracts a verified `.aar` archive, compiles its `.mlpackage` once for this
    /// device's Neural Engine, deletes the uncompiled `.mlpackage`, and moves the
    /// ready bundle atomically into `bundleDirectoryURL`.
    nonisolated static func installVerifiedArchive(at archiveURL: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let staging = directoryURL.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        try BundleArchive.extract(archiveURL: archiveURL, to: staging)

        let packageURL = staging.appendingPathComponent("SimplePolishEditTagger.mlpackage", isDirectory: true)
        guard fm.fileExists(atPath: packageURL.path) else {
            throw Failure.corruptBundle
        }
        let compiledTemp = try await MLModel.compileModel(at: packageURL)
        let compiledDest = staging.appendingPathComponent("SimplePolishEditTagger.mlmodelc", isDirectory: true)
        try? fm.removeItem(at: compiledDest)
        try fm.moveItem(at: compiledTemp, to: compiledDest)
        try? fm.removeItem(at: packageURL)

        if fm.fileExists(atPath: bundleDirectoryURL.path) {
            try fm.removeItem(at: bundleDirectoryURL)
        }
        try fm.moveItem(at: staging, to: bundleDirectoryURL)
    }

    enum Failure: LocalizedError {
        case notInstalled
        case empty
        case corruptBundle

        var errorDescription: String? {
            switch self {
            case .notInstalled: "Open SimplePolish once so it can download its models."
            case .empty: "There was nothing to keep after cleanup."
            case .corruptBundle: "The cleanup model bundle was incomplete. Try downloading again."
            }
        }
    }

    /// Cleans `text` on Apple's Neural Engine, loading the CoreML runner for this call
    /// and releasing it afterward so the keyboard carries zero idle memory.
    ///
    /// Leading and trailing whitespace around `text` is preserved verbatim.
    @MainActor
    static func clean(_ text: String, layout: Layout) async throws -> String {
        guard isInstalled else { throw Failure.notInstalled }
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let coreRange = text.range(of: core), !core.isEmpty else { throw Failure.empty }
        guard !CleanupPrompt.isPureFiller(core) else { throw Failure.empty }
        let leading = String(text[..<coreRange.lowerBound])
        let trailing = String(text[coreRange.upperBound...])

        let earlier = running
        let work = Task<String, Error>.detached(priority: .userInitiated) {
            _ = await earlier?.result
            try Task.checkCancellation()
            let started = Date()
            EventLog.write("cleanup start chars=\(core.count)")
            do {
                let runner = try EditTaggerRunner(bundleDirectory: bundleDirectoryURL)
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

    private nonisolated static func cleanCore(_ core: String, layout: Layout, runner: EditTaggerRunner) async throws -> String {
        switch layout {
        case .makeParagraphs:
            let joined = try await cleanChunkedLine(core, runner: runner)
            return Paragraphs.split(joined, maximumSentences: Paragraphs.dictationMaximumSentences)
        case .keepTheWriters:
            return try await cleanPreservingParagraphBreaks(core, runner: runner)
        }
    }

    private nonisolated static func cleanPreservingParagraphBreaks(
        _ core: String,
        runner: EditTaggerRunner
    ) async throws -> String {
        let originalBlocks = blocks(of: core)
        var cleanedBlocks: [(text: String, isBreak: Bool)] = []
        cleanedBlocks.reserveCapacity(originalBlocks.count)

        for block in originalBlocks {
            try Task.checkCancellation()
            guard !block.isBreak else {
                cleanedBlocks.append(block)
                continue
            }
            let trimmed = block.text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !CleanupPrompt.isPureFiller(trimmed) else {
                cleanedBlocks.append(("", false))
                continue
            }

            let (prefix, body) = splitBulletPrefix(block.text)
            guard !body.isEmpty else {
                cleanedBlocks.append(("", false))
                continue
            }
            let cleanedBody = try await cleanChunkedLine(body, runner: runner)
            if cleanedBody.isEmpty {
                cleanedBlocks.append(("", false))
            } else {
                let expanded = Paragraphs.split(cleanedBody, maximumSentences: Paragraphs.typedMaximumSentences)
                cleanedBlocks.append((prefix + expanded, false))
            }
        }
        return joinDroppingEmptyLines(cleanedBlocks)
    }

    /// Cleans a line by splitting into sentence chunks of at most ~80 words so every
    /// forward pass fits comfortably inside the fixed 128-token ANE window.
    private nonisolated static func cleanChunkedLine(_ line: String, runner: EditTaggerRunner) async throws -> String {
        let chunks = sentenceChunks(of: line, maxWords: 80)
        var outputs: [String] = []
        outputs.reserveCapacity(chunks.count)

        for chunk in chunks {
            try Task.checkCancellation()
            if CleanupPrompt.isPureFiller(chunk) { continue }
            let candidates = await MainActor.run {
                runner.spellingEngine.spellingCandidates(for: chunk)
            }
            let cleaned = try runner.cleanLine(chunk, spellingCandidates: candidates)
            if !cleaned.isEmpty {
                outputs.append(cleaned)
            }
        }
        return outputs.joined(separator: " ")
    }

    private nonisolated static func splitBulletPrefix(_ line: String) -> (prefix: String, body: String) {
        guard let regex = try? NSRegularExpression(pattern: "^(\\s*(?:[-*•]\\s+)?)(.*)$"),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        else {
            return ("", line.trimmingCharacters(in: .whitespaces))
        }
        let ns = line as NSString
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces))
    }

    private nonisolated static func sentenceChunks(of text: String, maxWords: Int) -> [String] {
        let wordCount = text.split(whereSeparator: \.isWhitespace).count
        if wordCount <= maxWords { return [text] }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        for range in tokenizer.tokens(for: text.startIndex..<text.endIndex) {
            let piece = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { sentences.append(piece) }
        }
        if sentences.isEmpty { return [text] }

        var chunks: [String] = []
        var current = ""
        var currentWords = 0
        for sentence in sentences {
            let words = sentence.split(whereSeparator: \.isWhitespace).count
            if currentWords > 0 && currentWords + words > maxWords {
                chunks.append(current)
                current = sentence
                currentWords = words
            } else {
                current = current.isEmpty ? sentence : "\(current) \(sentence)"
                currentWords += words
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    enum Layout {
        /// `Paragraphs` decides where dictation paragraph breaks go.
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

    /// The latest cleanup, which the next one waits for.
    @MainActor private static var running: Task<String, Error>?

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
