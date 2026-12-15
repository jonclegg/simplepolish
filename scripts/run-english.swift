import Foundation

// Writes the keyboard's output for every "input" in a JSON list, for scoring
// by scripts/frozen/score.py. Uses the iPhone pipeline on Apple Silicon.
// Compile with: swiftc -O -whole-module-optimization Shared/*.swift scripts/run-english.swift -o /tmp/run-english
// Run: /tmp/run-english /path/to/compiled-model cases.json outputs.json [--spelling-only]
// With --spelling-only just the spelling stage runs, on the text as given:
// what "outputs_for" in scripts/training/combine.py does without apply_tags.
@main
struct RunEnglish {
    static func main() async throws {
        var arguments = CommandLine.arguments
        let spellingOnly = arguments.last == "--spelling-only"
        if spellingOnly { arguments.removeLast() }
        precondition(arguments.count == 4, "Expected a compiled model directory, a JSON test set and an output path")
        let data = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
        let cases = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let runner = try EditTaggerRunner(bundleDirectory: URL(fileURLWithPath: arguments[1]))
        var outputs: [String] = []
        let started = Date()
        for example in cases {
            let input = example["input"] as! String
            if spellingOnly {
                let guesses = await MainActor.run { SpellingEngine.appleSpellGuesses(for: input) }
                outputs.append(try runner.applySpelling(input, appleGuesses: guesses))
            } else {
                outputs.append(try await CleanupModel.cleanCore(input, layout: .keepTheWriters, runner: runner))
            }
        }
        print(String(format: "%.1f ms a sentence", Date().timeIntervalSince(started) * 1000 / Double(cases.count)))
        try JSONSerialization.data(withJSONObject: outputs).write(to: URL(fileURLWithPath: arguments[3]))
    }
}
