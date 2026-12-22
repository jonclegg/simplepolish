import Foundation

/// Polish on iPhone: a chat model that fixes and rewords text while keeping
/// names like Opus as written. It is 2.4 GB, far too big for a keyboard, so it
/// runs only in the app; the keyboard hands it text through
/// `AppGroup.BigPolishJob`. Requests from behind another app use the CPU.
enum BigPolish {
    /// Gemma 4 E2B trained for this (scripts/bigpolish/training). It isn't
    /// published, so it is copied to the phone from a Mac (docs/big-polish.md).
    static let sizeLabel = "2.4 GB"
    static let fileName = "big-polish-half-size.gguf"
    /// Gemma 4's chat template with thinking off, as its own template renders it
    /// (the tokenizer adds `<bos>` in front).
    static let templateBeforeSystem = "<|turn>system\n"
    static let templateBetween = "<turn|>\n<|turn>user\n"
    static let templateAfterText = "<turn|>\n<|turn>model\n"
    /// What the model writes when its answer is finished.
    static let templateEndOfAnswer = "<turn|>"

    /// The one line the model was trained with (scripts/bigpolish/training/prompt.txt).
    static let systemPrompt = "Correct this text with as few changes as possible."

    /// Lives in the app's own storage: the keyboard never loads it.
    static var directoryURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("BigPolish", isDirectory: true)
    }

    static var modelURL: URL { directoryURL.appendingPathComponent(fileName) }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: modelURL.path) }

    /// llama.cpp's release has no Simulator library, so Polish exists only on a phone.
    static var isAvailable: Bool {
        #if canImport(llama) && !targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    enum Failure: LocalizedError {
        case notInstalled, unavailable

        var errorDescription: String? {
            switch self {
            case .notInstalled: "The Polish model isn't on this iPhone. It has to be copied from a Mac."
            case .unavailable: "Polish needs an iPhone; it doesn't run in the Simulator."
            }
        }
    }

    /// Removes the models this one replaced: Gemma 4 E4B, and the keyboard's own cleanup model.
    static func removeEarlierModels() throws {
        let fileManager = FileManager.default
        for entry in try fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
        where entry.lastPathComponent != fileName {
            try fileManager.removeItem(at: entry)
        }
        let cleanupModel = AppGroup.container.appendingPathComponent("cleanup-model", isDirectory: true)
        if fileManager.fileExists(atPath: cleanupModel.path) { try fileManager.removeItem(at: cleanupModel) }
    }

    /// The prompt for one piece of text: the template and system prompt as control
    /// text, the person's words as plain text so they can't change the template.
    static func segments(for text: String) -> [LlamaRunnerSegment] {
        [
            LlamaRunnerSegment(text: templateBeforeSystem, special: true),
            LlamaRunnerSegment(text: systemPrompt, special: false),
            LlamaRunnerSegment(text: templateBetween, special: true),
            LlamaRunnerSegment(text: text, special: false),
            LlamaRunnerSegment(text: templateAfterText, special: true),
        ]
    }

    /// Splits text into pieces of whole lines, each small enough to polish in one
    /// go, keeping the blank lines and line breaks between them. A single line
    /// longer than the limit is split after sentence ends, joined back with a
    /// space by `polish`; see `LlamaRunner.maximumContextTokens` for the budget.
    static func pieces(of text: String, maximumCharacters: Int = 1200) -> [Piece] {
        var pieces: [Piece] = []
        for (index, lines) in lineGroups(of: text, maximumCharacters: maximumCharacters).enumerated() {
            let group = lines.joined(separator: "\n")
            let separator = index == 0 ? "" : "\n"
            guard group.count > maximumCharacters else {
                pieces.append(Piece(separatorBefore: separator, text: group))
                continue
            }
            for (sentenceIndex, sentences) in sentenceGroups(of: group, maximumCharacters: maximumCharacters).enumerated() {
                pieces.append(Piece(separatorBefore: sentenceIndex == 0 ? separator : " ", text: sentences))
            }
        }
        return pieces
    }

    /// One piece of text and what joins it to the piece before.
    struct Piece: Equatable {
        let separatorBefore: String
        let text: String
    }

    /// Runs of sentences, split after `.`, `!` or `?` and a space, each up to the
    /// limit (a single longer sentence stays whole).
    private static func sentenceGroups(of line: String, maximumCharacters: Int) -> [String] {
        // Split on single spaces so joining with single spaces gives back the line exactly.
        var sentences: [String] = []
        var sentence: [Substring] = []
        for word in line.split(separator: " ", omittingEmptySubsequences: false) {
            sentence.append(word)
            if let end = word.last, ".!?".contains(end) {
                sentences.append(sentence.joined(separator: " "))
                sentence = []
            }
        }
        if !sentence.isEmpty { sentences.append(sentence.joined(separator: " ")) }
        var groups: [String] = []
        var current: String?
        for sentence in sentences {
            if let group = current, group.count + 1 + sentence.count <= maximumCharacters {
                current = group + " " + sentence
            } else {
                if let group = current { groups.append(group) }
                current = sentence
            }
        }
        if let current { groups.append(current) }
        return groups
    }

    private static func lineGroups(of text: String, maximumCharacters: Int) -> [[Substring]] {
        var pieces: [[Substring]] = []
        var current: [Substring] = []
        var currentCharacters = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !current.isEmpty, currentCharacters + line.count > maximumCharacters {
                pieces.append(current)
                current = []
                currentCharacters = 0
            }
            current.append(line)
            currentCharacters += line.count + 1
        }
        pieces.append(current)
        return pieces
    }
}

extension BigPolish {
    /// Names the rewrite added or dropped: a capitalized word that isn't at the
    /// start of a sentence and has no counterpart on the other side, where a
    /// counterpart is the same word ignoring case and apostrophes, or a close
    /// spelling of it (so "Amzon" may become "Amazon", "Hubspot" "HubSpot").
    /// Empty when every name came through. On the AWS test sets this flags 52
    /// of 6,503 Gemma 4 E4B answers, such as "Layla is the autor of Harry
    /// Potter" coming back as "J.K. Rowling is the author of Harry Potter".
    static func changedNames(from input: String, to output: String) -> [String] {
        let inputWords = words(in: input)
        let outputWords = words(in: output)
        let shouting = tokens(in: input).filter { $0.count > 1 && $0 == $0.uppercased() && $0 != $0.lowercased() }.count >= 3
        let added = names(in: output).filter { !hasCounterpart($0, in: inputWords) }
        // Case is ignored: lowercasing a word capitalized by mistake ("so many
        // People") is a fix, and can't be told apart from a lowercased name.
        let dropped = names(in: input).filter { name in
            !hasCounterpart(name, in: outputWords) && !(shouting && name == name.uppercased())
        }
        return added + dropped
    }

    /// Words and the punctuation that can end a sentence, in order.
    private static func tokens(in text: String) -> [String] {
        let pattern = /[^\W\d_]+(?:['’-][^\W\d_]+)*|[.!?:;\n"“”(]/
        return text.matches(of: pattern).map { String($0.output) }
    }

    private static func words(in text: String) -> [String] {
        tokens(in: text).filter { $0.first?.isLetter == true }.map(normalized)
    }

    private static func names(in text: String) -> [String] {
        var names: [String] = []
        var atSentenceStart = true
        let tokens = tokens(in: text)
        for (index, token) in tokens.enumerated() {
            // A single capital and a period next to another such pair is an initial
            // (J.K. Rowling), not a sentence end; "I got an A. Then" still ends one.
            if token == ".", isInitial(at: index - 1, in: tokens) { continue }
            if token.first?.isLetter != true {
                if token != ";" { atSentenceStart = true }
                continue
            }
            let isPronounI = token == "I" || token.hasPrefix("I'") || token.hasPrefix("I’")
            if !atSentenceStart, token.contains(where: \.isUppercase), !isPronounI { names.append(token) }
            atSentenceStart = false
        }
        return names
    }

    private static func isInitial(at index: Int, in tokens: [String]) -> Bool {
        func isLetterBeforePeriod(_ position: Int) -> Bool {
            position >= 0 && position + 1 < tokens.count && tokens[position + 1] == "."
                && tokens[position].count == 1 && tokens[position].first?.isUppercase == true
        }
        return isLetterBeforePeriod(index) && (isLetterBeforePeriod(index - 2) || isLetterBeforePeriod(index + 2))
    }

    private static func normalized(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
    }

    private static func hasCounterpart(_ name: String, in words: [String]) -> Bool {
        let name = normalized(name)
        let allowed = max(1, name.count / 3)
        return words.contains { $0 == name || (name.count > 3 && editDistance(name, $0) <= allowed) }
    }

    static func editDistance(_ first: String, _ second: String) -> Int {
        let first = Array(first), second = Array(second)
        guard !first.isEmpty else { return second.count }
        guard !second.isEmpty else { return first.count }
        var previousRow = Array(0...second.count)
        for row in 1...first.count {
            var currentRow = [row] + Array(repeating: 0, count: second.count)
            for column in 1...second.count {
                let substitution = previousRow[column - 1] + (first[row - 1] == second[column - 1] ? 0 : 1)
                currentRow[column] = min(previousRow[column] + 1, currentRow[column - 1] + 1, substitution)
            }
            previousRow = currentRow
        }
        return previousRow[second.count]
    }
}

/// A prompt piece, defined outside `LlamaRunner` so code that builds prompts
/// also compiles for the Simulator, where llama.cpp isn't available.
struct LlamaRunnerSegment {
    let text: String
    let special: Bool
}

/// Caches the model for the current processor between requests.
actor BigPolishEngine {
    static let shared = BigPolishEngine()

    enum Processor {
        case cpu, gpu
    }

    #if canImport(llama) && !targetEnvironment(simulator)
    private var runner: LlamaRunner?
    #endif

    /// Prefill and decode timings of the last piece, for tests and the log.
    private(set) var lastTimings = ""

    #if canImport(llama) && !targetEnvironment(simulator)
    private func loadedRunner(for processor: Processor) throws -> LlamaRunner {
        if let runner, runner.processor == processor { return runner }
        runner = nil
        let started = Date()
        let loaded = try LlamaRunner(modelPath: BigPolish.modelURL.path, processor: processor)
        EventLog.write(String(format: "big polish loaded on \(processor) in %.2fs", Date().timeIntervalSince(started)))
        runner = loaded
        return loaded
    }
    #endif

    /// Loads the model ahead of the first request, so the first Polish
    /// doesn't wait ~5 s for it. A failure here shows on that first request.
    func preload(for processor: Processor) {
        #if canImport(llama) && !targetEnvironment(simulator)
        guard BigPolish.isInstalled, runner?.processor != processor else { return }
        do {
            // Every piece of text comes after the same instructions.
            let instructions = BigPolish.segments(for: "").prefix { !$0.text.isEmpty }
            try loadedRunner(for: processor).readAhead(instructions.map { LlamaRunner.Segment(text: $0.text, special: $0.special) })
        } catch {
            EventLog.write("big polish preload failed: \(error.localizedDescription)")
        }
        #endif
    }

    /// Frees the model's memory, for when the app leaves the front.
    func unload() {
        #if canImport(llama) && !targetEnvironment(simulator)
        runner = nil
        #endif
    }

    /// The polished text, and how many parts were left as typed because the
    /// rewrite changed a name or lost a link or number.
    struct Result: Equatable {
        let text: String
        let partsLeftAsTyped: Int
    }

    /// Polishes what was dictated, which arrives as one run of words, into paragraphs.
    func polishDictation(_ transcript: String, processor: Processor = .gpu) async throws -> Result {
        let result = try await polish(transcript, processor: processor)
        return Result(text: Paragraphs.split(result.text, maximumSentences: Paragraphs.dictationMaximumSentences),
                      partsLeftAsTyped: result.partsLeftAsTyped)
    }

    func polish(_ text: String, processor: Processor = .gpu) async throws -> Result {
        #if canImport(llama) && !targetEnvironment(simulator)
        guard BigPolish.isInstalled else { throw BigPolish.Failure.notInstalled }
        let started = Date()
        let runner = try loadedRunner(for: processor)
        var polished = ""
        var partsLeftAsTyped = 0
        for piece in BigPolish.pieces(of: text) {
            polished += piece.separatorBefore
            if let answer = try answer(for: piece.text, runner: runner) {
                polished += answer
                continue
            }
            // Only the sentence with the lost name or link is left as typed, not everything around it.
            let sentences = BigPolish.pieces(of: piece.text, maximumCharacters: 1)
            guard sentences.count > 1 else {
                polished += piece.text
                partsLeftAsTyped += 1
                continue
            }
            for sentence in sentences {
                polished += sentence.separatorBefore
                if let answer = try answer(for: sentence.text, runner: runner) {
                    polished += answer
                } else {
                    polished += sentence.text
                    partsLeftAsTyped += 1
                }
            }
        }
        EventLog.write(String(format: "polish chars=%d in %.2fs", text.count, Date().timeIntervalSince(started)))
        return Result(text: polished, partsLeftAsTyped: partsLeftAsTyped)
        #else
        throw BigPolish.Failure.unavailable
        #endif
    }

    #if canImport(llama) && !targetEnvironment(simulator)
    /// The model's correction, with the whitespace around the text kept, or nil
    /// when it drops or invents a name (Opus becoming something else, or a "fact"
    /// filled in) or loses a link or number.
    private func answer(for text: String, runner: LlamaRunner) throws -> String? {
        try Task.checkCancellation()
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return text }
        let segments = BigPolish.segments(for: core).map { LlamaRunner.Segment(text: $0.text, special: $0.special) }
        let answerTokens = try runner.tokenCount(core) * 2 + 64
        let written = try runner.complete(segments, correcting: core, answerTokens: answerTokens)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        lastTimings = runner.lastTimings
        guard !written.isEmpty, let restored = ProtectedText.restore(from: core, in: written) else {
            EventLog.write("polish answer not used: a link, code or number was lost")
            return nil
        }
        let changed = BigPolish.changedNames(from: core, to: restored)
        guard changed.isEmpty else {
            EventLog.write("polish answer not used, names changed: \(changed.joined(separator: ", "))")
            return nil
        }
        let leading = text.prefix { $0.isWhitespace }
        let trailing = String(text.reversed().prefix { $0.isWhitespace }.reversed())
        return leading + restored + trailing
    }
    #endif
}
