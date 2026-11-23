import Foundation

/// A short record of each cleanup (start, done or failed, with the process's
/// memory), written as it runs so a cleanup iOS kills for memory still leaves
/// its `start` behind with no `done`. The app copies it into Documents, where
/// a Mac can pull it with `xcrun devicectl device copy from`.
enum CleanupLog {
    private static let maximumBytes = 64 * 1024

    static var url: URL { AppGroup.container.appendingPathComponent("cleanup-log.txt") }

    static func write(_ event: String) {
        let stamp = Date().formatted(.iso8601.time(includingFractionalSeconds: true))
        let line = Data("\(stamp) \(Bundle.main.bundleIdentifier ?? "") \(event) footprint=\(footprintMB())MB\n".utf8)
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

    static func mirrorToDocuments() {
        let copy = URL.documentsDirectory.appendingPathComponent("cleanup-log.txt")
        try? FileManager.default.removeItem(at: copy)
        try? FileManager.default.copyItem(at: url, to: copy)
    }

    /// What iOS counts against the keyboard's memory limit.
    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }
}
