import Foundation

// Writes the keyboard's output for every "input" in a JSON list, for scoring
// by scripts/frozen/score.py. Uses the iPhone pipeline on Apple Silicon.
// Compile with: swiftc -O -whole-module-optimization Shared/*.swift scripts/run-english.swift -o /tmp/run-english
// Run: /tmp/run-english /path/to/compiled-model cases.json outputs.json [options]
//   --spelling-only         run just the apostrophe rule and the spelling stage: what
//                           scripts/training/ranker_experiment.py scores, without the model's other tags
//   --apple APPLE.json      use these spell-checker guesses (the file the Python scripts read: for each
//                           case, a list of [word, guesses]) in place of asking NSSpellChecker
//   --candidates OUT.json   with --spelling-only, also write every looked-at word's candidates, their
//                           numbers and scores for the first 300 cases, as ranker_experiment.py does
//   --every-case            with --candidates, write them for every case: what fit_ranker.py reads
@main
struct RunEnglish {
    static func main() async throws {
        var arguments = CommandLine.arguments
        func option(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name) else { return nil }
            let value = arguments[index + 1]
            arguments.removeSubrange(index...(index + 1))
            return value
        }
        let applePath = option("--apple")
        let candidatesPath = option("--candidates")
        let spellingOnly = arguments.contains("--spelling-only")
        let everyCase = arguments.contains("--every-case")
        arguments.removeAll { $0 == "--spelling-only" || $0 == "--every-case" }
        precondition(arguments.count == 4, "Expected a compiled model directory, a JSON test set and an output path")
        let data = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
        let cases = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let apple = try applePath.map { try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: $0))) as! [[[Any]]] }
        let runner = try EditTaggerRunner(bundleDirectory: URL(fileURLWithPath: arguments[1]))
        var outputs: [String] = []
        var candidates: [[String: Any]] = []
        let started = Date()
        for (number, example) in cases.enumerated() {
            let input = example["input"] as! String
            if let apple {
                let guesses = Dictionary(apple[number].map { ($0[0] as! String, $0[1] as! [String]) }, uniquingKeysWith: { $1 })
                SpellingEngine.appleSpellGuessesOverride = { _ in guesses }
            }
            if spellingOnly {
                let text = SpellingEngine.restoreMissingApostrophes(in: input)
                let guesses = await MainActor.run { SpellingEngine.appleSpellGuesses(for: text) }
                if candidatesPath != nil, everyCase || number < 300 {
                    let (cleaned, report) = try runner.applySpellingWithReport(text, appleGuesses: guesses)
                    outputs.append(cleaned)
                    for var word in report {
                        word["case"] = number
                        candidates.append(word)
                    }
                } else {
                    outputs.append(try runner.applySpelling(text, appleGuesses: guesses, pruneInPlace: candidatesPath == nil))
                }
            } else {
                outputs.append(try await CleanupModel.cleanCore(input, layout: .keepTheWriters, runner: runner))
            }
        }
        if candidatesPath == nil {
            print(String(format: "%.1f ms and %.1f model passes a sentence", Date().timeIntervalSince(started) * 1000 / Double(cases.count),
                         Double(runner.forwardPassCount) / Double(cases.count)))
        }
        try JSONSerialization.data(withJSONObject: outputs).write(to: URL(fileURLWithPath: arguments[3]))
        if let candidatesPath {
            try JSONSerialization.data(withJSONObject: candidates).write(to: URL(fileURLWithPath: candidatesPath))
        }
    }
}
