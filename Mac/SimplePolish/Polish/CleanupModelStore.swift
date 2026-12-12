import Foundation
import Observation
import os

@MainActor
@Observable
final class CleanupModelStore {
    enum State: Equatable {
        case notInstalled
        case downloading(Double)
        case preparing
        case deleting
        case installed

        // The bundle is already installed while LocalCleaner loads it.
        // Its actor queues early requests behind prewarm.
        var canClean: Bool { self == .installed || self == .preparing }
    }

    private(set) var state: State = CleanupModel.isInstalled ? .installed : .notInstalled
    private(set) var lastError: String?
    let cleaner = LocalCleaner()

    func install() async {
        guard state == .notInstalled else { return }
        state = .downloading(0)
        lastError = nil
        let file = ModelMirror.Manifest.File(path: CleanupModel.fileName, size: CleanupModel.byteCount)
        let archive = CleanupModel.directoryURL.appendingPathComponent(file.path + ".unverified")
        defer { try? FileManager.default.removeItem(at: archive) }
        do {
            try Self.removeAbandonedStaging(in: CleanupModel.directoryURL)
            let lastStep = OSAllocatedUnfairLock(initialState: -1)
            try await ModelMirror.downloadFile(file, from: CleanupModel.remoteURL, to: archive) { bytes in
                let step = bytes * 200 / file.size
                guard lastStep.withLock({ last in
                    defer { last = step }
                    return step != last
                }) else { return }
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.state else { return }
                    self.state = .downloading(Double(step) / 200)
                }
            }
            try await Self.installArchive(at: archive, into: CleanupModel.bundleDirectoryURL)
            await prepare()
        } catch {
            reportFailure(error)
        }
    }

    nonisolated static func removeAbandonedStaging(in directory: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return }
        let prefix = "staging-"
        for item in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let name = item.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else { continue }
            try files.removeItem(at: item)
        }
    }

    nonisolated static func installArchive(at archive: URL, into destination: URL) async throws {
        guard try CleanupModel.fileSHA256(at: archive) == CleanupModel.sha256 else {
            throw CleanupError.checksumMismatch
        }
        try await CleanupModel.installVerifiedArchive(at: archive, into: destination)
    }

    func prepare() async {
        state = .preparing
        do {
            try await cleaner.prewarm()
            CleanupModel.removeSupersededFiles()
            state = .installed
        } catch {
            reportFailure(error)
        }
    }

    private func reportFailure(_ error: Error) {
        state = .notInstalled
        lastError = error.localizedDescription
        Diagnostics.log("cleanup: \(Diagnostics.describe(error))")
    }

    func delete() async {
        guard state == .installed else { return }
        state = .deleting
        await cleaner.unload()
        do {
            try FileManager.default.removeItem(at: CleanupModel.bundleDirectoryURL)
            state = .notInstalled
            lastError = nil
        } catch {
            state = CleanupModel.isInstalled ? .installed : .notInstalled
            lastError = error.localizedDescription
        }
    }
}
