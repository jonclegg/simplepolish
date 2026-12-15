import Foundation

// Writes the keyboard's output for every "input" in a JSON list, for scoring
// by scripts/score-frozen.py. Uses the iPhone pipeline on Apple Silicon.
// Compile with: swiftc -O -whole-module-optimization Shared/*.swift scripts/run-english.swift -o /tmp/run-english
// Run: /tmp/run-english /path/to/compiled-model cases.json outputs.json
@main
struct RunEnglish {
    static func main() async throws {
        let arguments = CommandLine.arguments
        precondition(arguments.count == 4, "Expected a compiled model directory, a JSON test set and an output path")
        let data = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
        let cases = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let runner = try EditTaggerRunner(bundleDirectory: URL(fileURLWithPath: arguments[1]))
        var outputs: [String] = []
        for example in cases {
            let input = example["input"] as! String
            outputs.append(try await CleanupModel.cleanCore(input, layout: .keepTheWriters, runner: runner))
        }
        try JSONSerialization.data(withJSONObject: outputs).write(to: URL(fileURLWithPath: arguments[3]))
    }
}
