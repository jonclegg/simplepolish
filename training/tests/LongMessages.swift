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
        print("Long messages and literal preservation passed")
    }
}
