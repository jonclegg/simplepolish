import Foundation

@main
enum LongMessages {
    static func main() async throws {
        precondition(CommandLine.arguments.count == 3, "Expected the compiled model and weights directories")
        let runner = try EditTaggerRunner(bundleDirectory: URL(fileURLWithPath: CommandLine.arguments[1]))
        let intent = try Intent(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
        let note = Array(repeating: "We need to book the train before the last tickets are gone. Please ask mark if he needs a ride.", count: 9)
            .joined(separator: " ")
        let output = try await intent.clean(note, runner: runner)
        let expected = note.replacingOccurrences(of: "ask mark", with: "ask Mark")
        precondition(output == Paragraphs.split(expected, maximumSentences: Paragraphs.typedMaximumSentences), output)

        let list = (1...20).map { "- Visit https://example.org/route/\($0)?from=bath&to=reading." }
            .joined(separator: "\n")
        let message = "\(list)\n\nPlease ask mark if he needs a ride."
        let cleaned = try await intent.clean(message, runner: runner)
        precondition(cleaned == "\(list)\n\nPlease ask Mark if he needs a ride.", cleaned)
        try await checkWindowEdges(runner: runner, intent: intent)
        print("Long messages and literal preservation passed")
    }

    static func checkWindowEdges(runner: EditTaggerRunner, intent: Intent) async throws {
        let name = "Send it to Priya, I mean Jane\nSmith."
        let unchanged = try await CleanupModel.cleanCore(name, layout: .keepTheWriters, tokenizer: runner.tokenizer) { chunk, moreTextFollows in
            let words = RoBERTaTokenizer.tokenizeGECToRLine(chunk)
            let scores = Array(repeating: Intent.Score(name: 0, preserve: 0, restart: 100), count: words.count)
            precondition(Revision.range(in: words, scores: scores, moreTextFollows: moreTextFollows) == nil)
            return chunk
        }
        precondition(unchanged == name)

        let contractions = Array(repeating: "im here", count: 34).joined(separator: " ")
        let expanded = try await CleanupModel.cleanCore(contractions, layout: .keepTheWriters, tokenizer: runner.tokenizer) { chunk, _ in
            let words = ["$START"] + RoBERTaTokenizer.tokenizeGECToRLine(chunk)
            precondition(runner.tokenizer.encodeGECToRWords(words, maxLength: .max).tokenIds.count <= 108)
            return chunk
        }
        precondition(expanded == contractions.replacingOccurrences(of: "im here", with: "I'm here"))
        let output = try await intent.clean(contractions, runner: runner)
        precondition(!output.isEmpty)
    }
}
