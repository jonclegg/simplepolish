import XCTest
@testable import SimplePolish

final class CleanupModelTests: XCTestCase {
    func testReadinessDuringWarmup() {
        XCTAssertTrue(CleanupModelStore.State.preparing.canClean)
        XCTAssertTrue(CleanupModelStore.State.installed.canClean)
        XCTAssertFalse(CleanupModelStore.State.downloading(1).canClean)
        XCTAssertFalse(CleanupModelStore.State.deleting.canClean)
        XCTAssertFalse(CleanupModelStore.State.notInstalled.canClean)
    }

    func testRetryRemovesOnlyAbandonedStaging() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let staging = directory.appendingPathComponent("staging-\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        let kept = ["staging-notes", CleanupModel.bundleFolderName, CleanupModel.fileName + ".unverified.partial"]
        for name in kept {
            try Data("keep".utf8).write(to: directory.appendingPathComponent(name))
        }
        try CleanupModelStore.removeAbandonedStaging(in: directory)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: directory.path).sorted(), kept.sorted())
    }

    func testSpokenWeekdayCorrectionsRequireADateCue() {
        XCTAssertEqual(SpellingEngine.resolvingSpokenWeekdayCorrections(in: "Next Friday, no, wait, Monday at noon"),
                       "Next Monday at noon")
        for text in ["Tell Tuesday no wait Wednesday", "On Friday no wait is expected.", "By May no wait June",
                     "On Friday. No wait Monday.", "On Friday no wait for Sunday."] {
            XCTAssertEqual(SpellingEngine.resolvingSpokenWeekdayCorrections(in: text), text)
        }
    }

    func testScoringNetworkFileMustHaveTheRightShape() throws {
        func ranker(_ json: String) throws -> SpellingDecision.Ranker {
            try JSONDecoder().decode(SpellingDecision.Ranker.self, from: Data(json.utf8))
        }
        let weights = Array(repeating: "0", count: SpellingDecision.numberCount).joined(separator: ",")
        let oneNet = #"{"a_weight": [[\#(weights)]], "a_bias": [0], "b_weight": [[2]], "b_bias": [1]}"#
        let good = try ranker(#"{"bar": 0.5, "pre_nets": [\#(oneNet)], "nets": [\#(oneNet)]}"#)
        XCTAssertEqual(good.score(Array(repeating: 1, count: SpellingDecision.numberCount)), 1)
        XCTAssertEqual(good.preScore(Array(repeating: 1, count: SpellingDecision.numberCount)), 1)
        XCTAssertThrowsError(try ranker(#"{"bar": 0.5, "pre_nets": [], "nets": [\#(oneNet)]}"#))
        XCTAssertThrowsError(try ranker(#"{"bar": 0.5, "nets": [\#(oneNet)]}"#))
        XCTAssertThrowsError(try ranker(#"{"bar": 0.5, "pre_nets": [{"a_weight": [[0, 0]], "a_bias": [0], "b_weight": [[2]], "b_bias": [1]}], "nets": [\#(oneNet)]}"#))
        XCTAssertThrowsError(try ranker(#"{"bar": 0.5, "pre_nets": [\#(oneNet)], "nets": []}"#))
        XCTAssertThrowsError(try ranker(#"{"bar": 0.5, "pre_nets": [\#(oneNet)], "nets": [{"a_weight": [[0, 0]], "a_bias": [0], "b_weight": [[2]], "b_bias": [1]}]}"#))
        XCTAssertThrowsError(try ranker(#"{"bar": 0.5, "pre_nets": [\#(oneNet)], "nets": [{"a_weight": [[\#(weights)]], "a_bias": [], "b_weight": [[2]], "b_bias": [1]}]}"#))
        XCTAssertThrowsError(try ranker(#"{"bar": 0.5, "pre_nets": [\#(oneNet)], "nets": [{"a_weight": [[\#(weights)]], "a_bias": [0], "b_weight": [[]], "b_bias": [1]}]}"#))
    }

    func testDialectAndMorphologicalGuards() {
        XCTAssertTrue(SpellingDecision.isDialectVariant("favours", "favors"))
        XCTAssertTrue(SpellingDecision.isDialectVariant("computerised", "computerized"))
        XCTAssertFalse(SpellingDecision.isDialectVariant("surprise", "surprize"))
        XCTAssertEqual(SpellingDecision.americanizedForm("surprising"), "surprising")
        XCTAssertEqual(SpellingDecision.americanizedForm("advertising"), "advertising")
        XCTAssertEqual(SpellingDecision.americanizedForm("summarising"), "summarizing")

        XCTAssertEqual(EditTaggerRunner.pluralForm(of: "life"), "lives")
        XCTAssertEqual(EditTaggerRunner.pluralForm(of: "city"), "cities")
        XCTAssertEqual(EditTaggerRunner.pluralForm(of: "illness"), "illnesses")
        XCTAssertEqual(EditTaggerRunner.singularForm(of: "lives"), "life")
        XCTAssertTrue(EditTaggerRunner.isMorphologicalPair("use", "using"))
        XCTAssertTrue(EditTaggerRunner.isMorphologicalPair("need", "needed"))
        XCTAssertTrue(EditTaggerRunner.isMorphologicalPair("tired", "tiring"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("elevenish", "eleven"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("homeless", "home"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("way", "was"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("die", "did"))
        XCTAssertFalse(EditTaggerRunner.isMorphologicalPair("smh", "shut"))
    }

    func testSharedModelMetadata() {
        XCTAssertEqual(CleanupModel.displayName, "SimplePolish v10")
        XCTAssertEqual(CleanupModel.fileName, "simplepolish-edittagger-v10.aar")
        XCTAssertEqual(CleanupModel.byteCount, 375_320_519)
        XCTAssertEqual(CleanupModel.sizeLabel, "358 MB")
        XCTAssertEqual(CleanupModel.remoteURL.lastPathComponent, CleanupModel.fileName)
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-edittagger-v9.aar"))
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-edittagger-v8.aar"))
        XCTAssertTrue(CleanupPrompt.supersededFileNames.contains("simplepolish-edittagger-v7.aar"))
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
        let corrected = try await cleaner.clean("let's meet on tuesday no wait wednesday at three")
        XCTAssertEqual(corrected, "Let's meet on Wednesday at three.")
        try await checkExamples("sentence-endings", with: cleaner)
        try await checkExamples("english-development", with: cleaner)
        try await checkExamples("spelling-development", with: cleaner)
        try await checkExamples("context-spelling", with: cleaner)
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
