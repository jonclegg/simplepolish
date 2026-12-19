import Foundation
import os

/// A short record of what the app and keyboard did (setup steps, recordings,
/// each cleanup step), with timings and memory, written line by line so work
/// iOS kills still leaves its last step behind. A cleanup `start` with no
/// `done` means it was killed. The app copies the log into its Documents when
/// it opens, where a Mac can pull it with `xcrun devicectl device copy from`.
enum EventLog {
    private static let maximumBytes = 128 * 1024

    static var url: URL { AppGroup.container.appendingPathComponent("simplepolish-log.txt") }

    static func write(_ event: String) {
        let stamp = Date().formatted(.iso8601.time(includingFractionalSeconds: true))
        let source = Bundle.main.bundleIdentifier?.hasSuffix(".Keyboard") == true ? "keyboard" : "app"
        let available: String
        #if os(iOS) && !targetEnvironment(simulator)
        available = " avail=\(Int(os_proc_available_memory() / 1_048_576))MB"
        #else
        available = ""
        #endif
        let line = Data("\(stamp) \(source) \(event) \(memoryUsage())\(available)\n".utf8)
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int, size > maximumBytes,
           let old = try? Data(contentsOf: url) {
            try? old.suffix(maximumBytes / 2).write(to: url)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? line.write(to: url)
            return
        }
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.synchronize()
        try? handle.close()
    }

    /// Copies the log and the History into Documents, the one place a Mac can read them from.
    static func mirrorToDocuments() {
        for source in [url, History.url] {
            let copy = URL.documentsDirectory.appendingPathComponent(source.lastPathComponent)
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: source, to: copy)
        }
    }

    /// The process high-water mark includes temporary allocations between log entries.
    private static func memoryUsage() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "memoryError=\(result)" }
        return "footprint=\(info.phys_footprint / 1_048_576)MB peakBytes=\(info.ledger_phys_footprint_peak)"
    }
}
