import Foundation

/// Downloads one file to a destination, reporting bytes as they arrive, and
/// refuses a file of the wrong size so a cut-off download is never kept.
final class FileDownload: NSObject, URLSessionDownloadDelegate {
    enum Failure: LocalizedError {
        case status(Int)
        case size(expected: Int, got: Int)

        var errorDescription: String? {
            switch self {
            case .status(let code): "The download failed (HTTP \(code)). Check your connection and try again."
            case let .size(expected, got): "The download was \(got) bytes, not \(expected). Try again."
            }
        }
    }

    private let expectedBytes: Int
    private let destination: URL
    private let onBytes: @Sendable (Int) -> Void
    private var continuation: CheckedContinuation<Void, Error>?

    private init(expectedBytes: Int, destination: URL, onBytes: @escaping @Sendable (Int) -> Void) {
        self.expectedBytes = expectedBytes
        self.destination = destination
        self.onBytes = onBytes
    }

    static func fetch(_ url: URL, expectedBytes: Int, to destination: URL, onBytes: @escaping @Sendable (Int) -> Void) async throws {
        let download = FileDownload(expectedBytes: expectedBytes, destination: destination, onBytes: onBytes)
        let session = URLSession(configuration: .default, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onBytes(Int(totalBytesWritten))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is deleted when this returns, so it moves now.
        do {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw Failure.status(status) }
            let size = (try FileManager.default.attributesOfItem(atPath: location.path)[.size]) as? Int ?? 0
            guard size == expectedBytes else { throw Failure.size(expected: expectedBytes, got: size) }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            continuation?.resume()
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
