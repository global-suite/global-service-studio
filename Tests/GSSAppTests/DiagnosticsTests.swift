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

    func testGoingLiveIsJournaledByItemKindIdAndSlideEvenWhileTheLibraryIsBusy() throws {
        let (state, diagnostics) = state()
        state.perform(.openPlan(Plan(title: "Invented Service", items: [PlanItem(id: "item-1", kind: .song, title: "Invented Hymn", song: hymn.id)]), songs: [hymn]))
        state.fileQueue.suspend()
        defer { state.fileQueue.resume() }
        [AppCommand.goToSlide(0), .clearSlide, .selectOutputScreen(7), .showAudienceOutput(true), .selectOutputScreen(nil)].forEach(state.perform)
        let events = try events(diagnostics)
        XCTAssertEqual(events.map(\.name), ["live", "clearSlide", "outputShown", "outputLost"])
        XCTAssertEqual([events[0].kind, events[0].item, events[0].slide.map(String.init), events[2].output], ["song", "item-1", "0", "audience"])
        XCTAssertFalse(try text(diagnostics).contains("Invented"), "no title or words")
        XCTAssertEqual([AppCommand.loadSong(hymn), .setServiceInfo(title: "Invented", date: "2026-11-29")].map(\.diagnosticName), ["loadSong", "setServiceInfo"], "a stall's command has no values")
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
}
