import Darwin
import Foundation

// Compile with: swiftc -O -whole-module-optimization Shared/*.swift scripts/evaluate-english.swift -o /tmp/evaluate-english
// Run: /tmp/evaluate-english /path/to/compiled-model /path/to/cases.json
// Use the iPhone pipeline on Apple Silicon. The system spelling service is
// different on iOS, so also run PolishFidelityTests on a physical device.
@main
struct EvaluateEnglish {
    struct Example: Decodable {
        let group: String
        let input: String
        let expected: String
    }

    struct Score {
        var correct = 0
        var total = 0
        mutating func add(_ success: Bool) {
            total += 1
            if success { correct += 1 }
        }
    }

    static func footprint() -> task_vm_info_data_t {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS)
        return info
    }

    static func main() async throws {
        let arguments = CommandLine.arguments
        precondition(arguments.count == 3, "Expected a compiled model directory and a JSON test set")
        let data = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
        let cases = try JSONDecoder().decode([Example].self, from: data)
        precondition(!cases.isEmpty && Set(cases.map(\.input)).count == cases.count, "Empty or duplicate test inputs")
        let initial = footprint().phys_footprint
        let runner = try EditTaggerRunner(bundleDirectory: URL(fileURLWithPath: arguments[1]))
        var scores: [String: Score] = [:]
        var times: [Double] = []
        for example in cases {
            let start = Date()
            let result = try await CleanupModel.cleanCore(example.input, layout: .keepTheWriters, runner: runner)
            times.append(Date().timeIntervalSince(start) * 1000)
            let correct = result == example.expected
            scores[example.group, default: Score()].add(correct)
            scores[example.input == example.expected ? "preserve" : "repair", default: Score()].add(correct)
            if !correct {
                print("\(example.group): \(example.input) → \(result) | expected: \(example.expected)")
            }
        }
        for (group, score) in scores.sorted(by: { $0.key < $1.key }) {
            print("\(group): \(score.correct)/\(score.total)")
        }
        times.sort()
        let peak = Double(footprint().ledger_phys_footprint_peak)
        print(String(format: "Mac peak footprint %.1f MiB, increase %.1f MiB", peak / 1048576, (peak - Double(initial)) / 1048576))
        print(String(format: "Median %.1f ms, p95 %.1f ms", times[times.count / 2], times[Int(Double(times.count) * 0.95)]))
    }
}
