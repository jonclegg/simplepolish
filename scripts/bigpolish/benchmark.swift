import Foundation

/// Times Big Polish's own decoding code on a Mac GPU and saves its answers.
/// Built and run by `benchmark.sh`.
///
/// Arguments: MODEL.gguf CASES.json OUTPUTS.json gpu|cpu CASES_PER_TEXT TEXTS
/// `CASES_PER_TEXT` neighbouring cases are joined into one text, because people
/// polish paragraphs and the test sets are single sentences.

/// The app's log needs its App Group, which a command-line tool doesn't have.
enum EventLog {
    static func write(_ event: String) {}
}

/// The regular Polish exists only on iPhone, and the benchmark never calls it.
extension CleanupModel {
    static func clean(_ text: String, layout: Layout) async throws -> String {
        fatalError("The benchmark times Big Polish alone")
    }
}

struct Case: Decodable { let input: String }

@main
struct Benchmark {
    static func main() throws {
        let arguments = CommandLine.arguments
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[2])))
        let casesPerText = Int(arguments[5])!
        let texts = stride(from: 0, to: cases.count, by: casesPerText).prefix(Int(arguments[6])!).map { start in
            cases[start..<min(start + casesPerText, cases.count)].map(\.input).joined(separator: " ")
        }
        let runner = try LlamaRunner(modelPath: arguments[1], processor: arguments[4] == "cpu" ? .cpu : .gpu)
        func polish(_ text: String) throws -> String {
            let segments = BigPolish.segments(for: text).map { LlamaRunner.Segment(text: $0.text, special: $0.special) }
            return try runner.complete(segments, correcting: text, answerTokens: runner.tokenCount(text) * 2 + 64)
        }
        // The first run maps the weights in and builds the GPU programs.
        _ = try polish("Thanks, see you tomorow.")
        var answers: [String] = []
        var seconds: [Double] = []
        for text in texts {
            let started = Date()
            answers.append(try polish(text))
            seconds.append(Date().timeIntervalSince(started))
            print(String(format: "%.2fs", seconds.last!), runner.lastTimings)
        }
        try JSONEncoder().encode(answers).write(to: URL(fileURLWithPath: arguments[3]))
        let words = texts.map { $0.split(separator: " ").count }.reduce(0, +)
        print(String(format: "%d texts, %d words: %.2fs total, median %.2fs", texts.count, words,
                     seconds.reduce(0, +), seconds.sorted()[seconds.count / 2]))
    }
}
