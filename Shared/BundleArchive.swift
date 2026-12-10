import AppleArchive
import Foundation
import System

/// Extracts an Apple Archive (`.aar`, LZFSE-compressed) into a destination directory
/// using Apple's built-in `AppleArchive` framework (zero third-party dependencies).
enum BundleArchive {
    enum ArchiveError: LocalizedError {
        case openSource
        case openDecompression
        case openDecode
        case openExtract
        case extractFailed

        var errorDescription: String? {
            switch self {
            case .openSource: "Couldn't open the downloaded cleanup model archive."
            case .openDecompression: "Couldn't decompress the cleanup model archive."
            case .openDecode: "Couldn't read the cleanup model archive."
            case .openExtract: "Couldn't create the cleanup model directory."
            case .extractFailed: "Couldn't extract the cleanup model archive."
            }
        }
    }

    static func extract(archiveURL: URL, to destinationDirectory: URL) throws {
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        guard let readStream = ArchiveByteStream.fileStream(
            path: FilePath(archiveURL.path),
            mode: .readOnly,
            options: [],
            permissions: FilePermissions(rawValue: 0o644)
        ) else { throw ArchiveError.openSource }
        defer { try? readStream.close() }

        guard let decompressStream = ArchiveByteStream.decompressionStream(readingFrom: readStream) else {
            throw ArchiveError.openDecompression
        }
        defer { try? decompressStream.close() }

        guard let decodeStream = ArchiveStream.decodeStream(readingFrom: decompressStream) else {
            throw ArchiveError.openDecode
        }
        defer { try? decodeStream.close() }

        guard let extractStream = ArchiveStream.extractStream(
            extractingTo: FilePath(destinationDirectory.path),
            flags: [.ignoreOperationNotPermitted]
        ) else { throw ArchiveError.openExtract }
        defer { try? extractStream.close() }

        let processed = try ArchiveStream.process(readingFrom: decodeStream, writingTo: extractStream)
        guard processed > 0 else { throw ArchiveError.extractFailed }
    }
}
