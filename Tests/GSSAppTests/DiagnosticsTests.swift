import Foundation
import GSSCore
import GSSLibrary
import XCTest
@testable import GSSApp

/// ADR 0014: the journal of operator-level events, the logged causes of alerts and the watchdog in normal use. Every text here is invented.
@MainActor final class DiagnosticsTests: XCTestCase {
    private let hymn = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])

    private func temporaryFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DiagnosticsTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A state in `TestHome` whose journal is in `folder`, a new temporary folder by default.
    private func state(journal folder: URL? = nil) -> (AppState, Diagnostics) {
        _ = TestHome.folder
        let diagnostics = Diagnostics(folder: folder ?? temporaryFolder())
        return (AppState(settings: nil, diagnostics: diagnostics), diagnostics)
    }

    /// The text of the journal's files, oldest first, once every event asked for so far is written.
    private func text(_ diagnostics: Diagnostics) throws -> String {
        let journal = try XCTUnwrap(diagnostics.journal), number = { (name: String) in Int(name.split(separator: ".")[1]) ?? 0 }
        journal.queue.sync {}
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: journal.folder.path)) ?? []).sorted { number($0) > number($1) }
        return try names.map { try String(contentsOf: journal.folder.appendingPathComponent($0), encoding: .utf8) }.joined()
    }

    private func events(_ diagnostics: Diagnostics) throws -> [DiagnosticEvent] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0.singleValueContainer().decode(String.self)) }
        return try text(diagnostics).split(separator: "\n").map { try decoder.decode(DiagnosticEvent.self, from: Data($0.utf8)) }
    }

    func testTheJournalAppendsJSONLinesOnItsOwnQueue() throws {
        let diagnostics = Diagnostics(folder: temporaryFolder()), journal = try XCTUnwrap(diagnostics.journal)
        journal.queue.suspend()
        journal.append(DiagnosticEvent(name: "live", kind: "song", item: "a", slide: 2))
        journal.append(DiagnosticEvent(name: "stall", ms: 250, activity: "nextSlide"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.folder.path), "nothing is written on the caller's thread")
        journal.queue.resume()
        XCTAssertTrue(try text(diagnostics).hasSuffix("}\n"))
        XCTAssertTrue(try text(diagnostics).contains("\n{\"activity\":\"nextSlide\",\"ms\":250,\"name\":\"stall\",\"time\":"), "keys are sorted")
        let events = try events(diagnostics)
        XCTAssertEqual(events.map { [$0.name, $0.kind, $0.item, $0.slide.map(String.init), $0.activity] }, [["live", "song", "a", "2", nil], ["stall", nil, nil, nil, "nextSlide"]])
        XCTAssertEqual(events[1].ms, 250)
        XCTAssertEqual(events[1].time.timeIntervalSinceNow, 0, accuracy: 60)
    }

    func testTheJournalRotatesAtItsCapAndKeepsItsFiles() throws {
        let diagnostics = Diagnostics(folder: temporaryFolder(), maxFileSize: 300, maxFiles: 3), journal = try XCTUnwrap(diagnostics.journal)
        for index in 0..<40 { journal.append(DiagnosticEvent(name: "event\(index)")) }
        journal.queue.sync {}
        let names = try FileManager.default.contentsOfDirectory(atPath: journal.folder.path).sorted()
        XCTAssertEqual(names, ["journal.1.jsonl", "journal.2.jsonl", "journal.jsonl"])
        for name in names { XCTAssertLessThanOrEqual(try Data(contentsOf: journal.folder.appendingPathComponent(name)).count, 300, name) }
        let kept = try events(diagnostics).map(\.name)
        XCTAssertEqual(kept, (40 - kept.count..<40).map { "event\($0)" }, "the newest events are kept, in order")
    }

    func testAFailingJournalNeverDisturbsTheApp() throws {
        let file = temporaryFolder()
        try Data().write(to: file)
        let (state, diagnostics) = state(journal: file)
        state.perform(.clearSlide)
        try XCTUnwrap(diagnostics.journal).queue.sync {}
        XCTAssertTrue(state.isCleared, "the command ran")
        XCTAssertEqual(try Data(contentsOf: file), Data(), "the journal could not write, and nothing else changed")
        try FileManager.default.removeItem(at: file)
        state.perform(.goToSlide(0))
        XCTAssertEqual(try events(diagnostics).map(\.name), ["live"], "the journal works again once its folder can be made")
    }

    /// A journal that cannot write logs it once per run of failures: a failed write marks the failure logged, a write that succeeds clears
    /// the mark, so the next failure is logged again.
    func testAJournalFailureIsLoggedOncePerRunOfFailures() throws {
        let file = temporaryFolder()
        let diagnostics = Diagnostics(folder: file), journal = try XCTUnwrap(diagnostics.journal)
        let logged = { journal.queue.sync {}; return journal.failureLogged.withLock { $0 } }
        XCTAssertFalse(logged())
        try Data().write(to: file)
        journal.append(DiagnosticEvent(name: "dropped"))
        XCTAssertTrue(logged(), "a failed write is logged")
        try FileManager.default.removeItem(at: file)
        journal.append(DiagnosticEvent(name: "written"))
        XCTAssertFalse(logged(), "a write that succeeds ends the run of failures")
        XCTAssertEqual(try events(diagnostics).map(\.name), ["written"])
        try FileManager.default.removeItem(at: file)
        try Data().write(to: file)
        journal.append(DiagnosticEvent(name: "dropped"))
        XCTAssertTrue(logged(), "the next failure is logged again")
    }

    func testGoingLiveIsJournaledByItemKindIdAndSlideEvenWhileTheLibraryIsBusy() throws {
        let (state, diagnostics) = state()
        let id = UUID().uuidString.lowercased()
        state.perform(.openPlan(Plan(title: "Invented Service", items: [PlanItem(id: id, kind: .song, title: "Invented Hymn", song: hymn.id)]), songs: [hymn]))
        state.fileQueue.suspend()
        defer { state.fileQueue.resume() }
        [AppCommand.goToSlide(0), .clearSlide, .selectOutputScreen(7), .showAudienceOutput(true), .selectOutputScreen(nil)].forEach(state.perform)
        let events = try events(diagnostics)
        XCTAssertEqual(events.map(\.name), ["live", "clearSlide", "outputShown", "outputLost"])
        XCTAssertEqual([events[0].kind, events[0].item, events[0].slide.map(String.init), events[2].output], ["song", id, "0", "audience"])
        XCTAssertFalse(try text(diagnostics).contains("Invented"), "no title or words")
        XCTAssertEqual([AppCommand.loadSong(hymn), .setServiceInfo(title: "Invented", date: "2026-11-29")].map(\.diagnosticName), ["loadSong", "setServiceInfo"], "a stall's command has no values")
    }

    /// S3a privacy: a service file written by hand or by another app can put words in an item's id or kind, so only a UUID id and a known kind are kept.
    func testOnlyAUUIDIdAndAKnownKindAreJournaled() {
        let id = UUID().uuidString
        let known = DiagnosticEvent(live: PlanItem(id: id, kind: .presentation), slide: 1)
        XCTAssertEqual([known.name, known.kind, known.item, known.slide.map(String.init)], ["live", "presentation", id, "1"])
        let invented = DiagnosticEvent(live: PlanItem(id: "Invented Hymn", kind: PlanItemKind(rawValue: "Invented kind")), slide: 0)
        XCTAssertEqual([invented.kind, invented.item], ["other", nil])
    }

    func testHidingAnOutputIsJournaledApartFromLosingItsDisplay() throws {
        let (state, diagnostics) = state()
        [AppCommand.selectOutputScreen(7), .showAudienceOutput(true), .showAudienceOutput(false), .showAudienceOutput(true), .selectOutputScreen(nil)].forEach(state.perform)
        XCTAssertEqual(try events(diagnostics).map { [$0.name, $0.output] },
                       [["outputShown", "audience"], ["outputHidden", "audience"], ["outputShown", "audience"], ["outputLost", "audience"]])
    }

    /// S3a privacy: a failure is journaled by type, domain and code, never by its description or path.
    func testAFailureNeverJournalsItsDescriptionOrPath() throws {
        let diagnostics = Diagnostics(folder: temporaryFolder())
        let error = CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: "/Users/someone/Invented Hymn.json", NSUnderlyingErrorKey: POSIXError(.ENOENT) as NSError])
        diagnostics.failed("The song could not be opened.", error, .library)
        let text = try text(diagnostics)
        XCTAssertTrue(text.contains("NSCocoaErrorDomain 260 under NSPOSIXErrorDomain 2"), text)
        XCTAssertFalse(text.contains("Invented") || text.contains("/Users"), text)
    }

    /// S3a privacy: a command's name never carries a path, title or list.
    func testDiagnosticNamesCarryNoValues() {
        let url = URL(fileURLWithPath: "/Users/someone/Invented Hymn.json")
        XCTAssertEqual([AppCommand.openService(url), .importMedia([url]), .setSongBackground(section: nil, file: url), .selectOutputScreen(nil), .clearAll].map(\.diagnosticName),
                       ["openService", "importMedia", "setSongBackground", "selectOutputScreen", "clearAll"])
    }

    /// S3a cap: one kept file (or zero asked for) never grows past the cap.
    func testAJournalOfOneFileStaysUnderItsCap() throws {
        for files in [1, 0] {
            let diagnostics = Diagnostics(folder: temporaryFolder(), maxFileSize: 300, maxFiles: files), journal = try XCTUnwrap(diagnostics.journal)
            for index in 0..<40 { journal.append(DiagnosticEvent(name: "event\(index)")) }
            journal.queue.sync {}
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: journal.folder.path), ["journal.jsonl"])
            XCTAssertLessThanOrEqual(try Data(contentsOf: journal.folder.appendingPathComponent("journal.jsonl")).count, 300)
        }
    }

    /// A library that cannot be opened is one failure, journaled once, however many files were imported.
    func testAnImportIntoALibraryThatCannotOpenJournalsOneFailure() throws {
        let (state, diagnostics) = state(), folder = temporaryFolder()
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        state.perform(.importMedia((1...3).map { URL(fileURLWithPath: "/Invented/\($0).png") }))
        let deadline = Date().addingTimeInterval(10)
        while state.isImportingMedia, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(try events(diagnostics).filter { $0.name == "failed" }.map(\.activity), ["Some files could not be added."])
        XCTAssertEqual(state.alert?.title, Strings.text("Some files could not be added."), "the alert still shows")
        XCTAssertTrue((1...3).allSatisfy { state.alert?.message.contains("\($0).png") ?? false }, "every refused file is listed")
    }

    /// A kind the app creates (the Add menu's, and songs) or GSSCore names is journaled as itself; a new one left out of the journal fails here.
    func testEveryKindTheAppCreatesIsJournaledAsItself() {
        for kind in PlanEditing.newKinds.map(\.kind) + [.song, .header, .item, .presentation, .media] {
            XCTAssertEqual(DiagnosticEvent(live: PlanItem(id: UUID().uuidString, kind: kind), slide: 0).kind, kind.rawValue)
        }
    }

    func testSavesOpensAndTheLibraryChoiceAreJournaledWithoutTitlesOrPaths() throws {
        let (state, diagnostics) = state(), folder = temporaryFolder()
        [AppCommand.chooseLibraryFolder(folder), .loadSong(hymn), .saveSong, .setServiceInfo(title: "Invented Service", date: "2026-11-29"), .saveService].forEach(state.perform)
        settle(state, turns: 3)
        state.perform(.openService(try XCTUnwrap(state.serviceFile)))
        settle(state)
        let plan = state.program.plan.id.uuidString.lowercased()
        XCTAssertEqual(try events(diagnostics).map { [$0.name, $0.item] }, [["libraryChosen", nil], ["songSaved", hymn.id.uuidString.lowercased()], ["serviceSaved", plan], ["serviceOpened", plan]])
        XCTAssertFalse(try text(diagnostics).contains("Invented") || text(diagnostics).contains(folder.lastPathComponent), "no title or path")
    }

    func testAFailedSaveJournalsItsCauseAndKeepsTheAlert() throws {
        let (state, diagnostics) = state(), folder = temporaryFolder()
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let plans = try Library.open(folder).plansFolder
        try FileManager.default.removeItem(at: plans)
        try Data().write(to: plans)
        [AppCommand.setServiceInfo(title: "Invented Service", date: "2026-11-29"), .saveService].forEach(state.perform)
        settle(state)
        XCTAssertEqual(state.alert, AppAlert(title: Strings.text("The service could not be saved."), message: Strings.libraryMessage(for: CocoaError(.fileWriteUnknown))))
        let failed = try XCTUnwrap(events(diagnostics).last)
        XCTAssertEqual([failed.name, failed.activity, failed.error?.contains("NSCocoaErrorDomain").description], ["failed", "The service could not be saved.", "true"], "\(failed)")
        XCTAssertFalse(try text(diagnostics).contains("Invented"))
    }

    func testAStallDuringACommandIsJournaledWithItsName() throws {
        let (state, diagnostics) = state()
        diagnostics.watchdog.start()
        defer { diagnostics.watchdog.stop() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        state.perform(.setMode(.live))
        Thread.sleep(forTimeInterval: 0.3)
        let deadline = Date().addingTimeInterval(5)
        while try !events(diagnostics).contains(where: { $0.name == "stall" }), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        let stalls = try events(diagnostics).filter { $0.name == "stall" }
        XCTAssertEqual(stalls.map(\.activity), ["setMode"])
        XCTAssertEqual(stalls.first?.ms ?? 0, 300, accuracy: 150)
    }

    /// S3a: a main thread that never answers, ended by Force Quit, still leaves a hang in the journal, once per ping, written while it is blocked;
    /// once it answers, the stall is journaled with its full duration.
    func testAHangIsJournaledOncePerPingWhileTheMainThreadIsStillBlocked() throws {
        let diagnostics = Diagnostics(folder: temporaryFolder(), hangThreshold: 0.3)
        diagnostics.watchdog.start()
        defer { diagnostics.watchdog.stop() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        diagnostics.watchdog.setActivity("block")
        // From here the main thread runs no queue or run loop, so no ping is answered; the journal is read through its own queue. Only events
        // of the block count: a busy machine can stall the main thread during the warm-up too.
        let block = { try self.events(diagnostics).filter { $0.activity == "block" } }, deadline = Date().addingTimeInterval(5)
        while try !block().contains(where: { $0.name == "hang" }), Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        Thread.sleep(forTimeInterval: 0.7)
        let blocked = try block()
        XCTAssertEqual(blocked.map(\.name), ["hang"], "one hang for the unanswered ping, and no stall before the answer")
        XCTAssertGreaterThanOrEqual(blocked.first?.ms ?? 0, 300)
        while try !block().contains(where: { $0.name == "stall" }), Date() < deadline + 5 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let stall = try XCTUnwrap(block().first { $0.name == "stall" })
        XCTAssertEqual(try block().map(\.name), ["hang", "stall"])
        XCTAssertGreaterThanOrEqual(stall.ms ?? 0, (blocked.first?.ms ?? 0) + 600, "the stall's full duration")
    }
}
