import XCTest
@testable import SimplePolish

final class CleanupModelTests: XCTestCase {
    func testSharedModelMetadata() {
        XCTAssertEqual(CleanupModel.displayName, "SimplePolish v6")
        XCTAssertEqual(CleanupModel.fileName, "simplepolish-edittagger-v6.aar")
        XCTAssertEqual(CleanupModel.byteCount, 154_963_119)
        XCTAssertEqual(CleanupModel.sizeLabel, "148 MB")
        XCTAssertEqual(CleanupModel.remoteURL.lastPathComponent, CleanupModel.fileName)
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-gemma3-4b-v4-Q4_K_M.gguf"))
        XCTAssertFalse(CleanupPrompt.supersededFileNames.contains(CleanupModel.fileName))
        XCTAssertEqual(CleanupModel.directoryURL.standardizedFileURL,
                       ModelCatalog.whisperDownloadBase.appendingPathComponent("cleanup", isDirectory: true).standardizedFileURL)
    }

    func testBadArchiveDoesNotReplaceAnExistingInstallation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("invalid.aar")
        let destination = directory.appendingPathComponent("installed")
        try Data("abc".utf8).write(to: archive)
        try Data("original".utf8).write(to: destination)
        XCTAssertEqual(try CleanupModel.fileSHA256(at: archive),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        do {
            try await CleanupModelStore.installArchive(at: archive, into: destination)
            XCTFail("Accepted a corrupt model")
        } catch CleanupError.checksumMismatch {}
        XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    }

    func testMissingBundle() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await LocalCleaner(directory: directory).fix("Please check this")
            XCTFail("Used an unrelated installation")
        } catch CleanupError.notInstalled {}
    }
}

final class CleanupModelIntegrationTests: XCTestCase {
    private struct Example: Decodable {
        let input: String
        let expected: String
    }

    func testVerifiedInstallDictationAndSelectedText() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["RUN_CLEANUP_IT"] == "1")
        let path = try XCTUnwrap(environment["CLEANUP_ARCHIVE"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await CleanupModelStore.installArchive(at: URL(fileURLWithPath: path), into: directory)
        XCTAssertTrue(CleanupModel.isInstalled(at: directory))
        let cleaner = LocalCleaner(directory: directory)
        try await cleaner.prewarm()
        try await checkExamples("sentence-endings", with: cleaner)
        try await checkExamples("english-development", with: cleaner)
        let reply = try await cleaner.clean("Uh uh.")
        XCTAssertEqual(reply, "Uh uh.")
        do {
            _ = try await cleaner.clean("um uh like")
            XCTFail("Expected empty response for pure filler")
        } catch CleanupError.emptyResponse {}

        try await checkCancellation(with: cleaner)
        await cleaner.unload()
        try FileManager.default.removeItem(at: directory)
        do {
            try await cleaner.prewarm()
            XCTFail("A removed model was still loaded")
        } catch CleanupError.notInstalled {}
    }

    private func checkExamples(_ name: String, with cleaner: LocalCleaner) async throws {
        let cases = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        for example in try JSONDecoder().decode([Example].self, from: Data(contentsOf: cases)) {
            let fixed = try await cleaner.fix(example.input)
            XCTAssertEqual(fixed, example.expected, example.input)
            if example.input.contains("\n") { continue }
            let dictated = try await cleaner.clean(example.input)
            XCTAssertEqual(dictated, example.expected, example.input)
        }
    }

    private func checkCancellation(with cleaner: LocalCleaner) async throws {
        let task = Task { try await cleaner.fix(String(repeating: "I will be there tomorrow. ", count: 80)) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected the fix to stop")
        } catch is CancellationError {}
    }
}
