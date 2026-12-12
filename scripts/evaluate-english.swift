import Darwin
import Foundation

// Compile with: swiftc -O -whole-module-optimization Shared/*.swift training/*.swift scripts/evaluate-english.swift -o /tmp/evaluate-english
// Run: /tmp/evaluate-english /path/to/compiled-model /path/to/cases.json [weights-directory]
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

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS)
        return info.phys_footprint
    }

    static func main() async throws {
        let arguments = CommandLine.arguments
        precondition((3...4).contains(arguments.count), "Expected a compiled model, JSON set and optional weights")
        let data = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
        let cases = try JSONDecoder().decode([Example].self, from: data)
        precondition(!cases.isEmpty && Set(cases.map(\.input)).count == cases.count, "Empty or duplicate test inputs")
        let initial = footprint()
        let runner = try EditTaggerRunner(bundleDirectory: URL(fileURLWithPath: arguments[1]))
        let intent = try arguments.dropFirst(3).first.map { try Intent(directory: URL(fileURLWithPath: $0)) }
        var peakSample = initial
        var scores: [String: Score] = [:]
        var times: [Double] = []
        for example in cases {
            let start = Date()
            let result: String
            if let intent {
                result = try await intent.clean(example.input, runner: runner)
            } else {
                result = try await CleanupModel.cleanCore(example.input, layout: .keepTheWriters, runner: runner)
            }
            times.append(Date().timeIntervalSince(start) * 1000)
            peakSample = max(peakSample, footprint())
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
        print(String(format: "Sampled footprint increase %.1f MiB", Double(peakSample - initial) / 1048576))
        print(String(format: "Median %.1f ms, p95 %.1f ms", times[times.count / 2], times[Int(Double(times.count) * 0.95)]))
    }
}
