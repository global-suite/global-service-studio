import Combine
import GSSCore
import GSSLibrary
import XCTest
@testable import GSSApp

/// ADR 0013, section 2 (issue #184): the open service and the song being edited save themselves a short pause after the last edit, and at once
/// when the operator leaves them or quits. Every text here is invented.
@MainActor final class AutosaveTests: XCTestCase {
    private let hymn = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])

    /// A state that autosaves after `delay`, with a new library, its own journal and drafts folder.
    private func autosaving(_ delay: TimeInterval = 0.3) throws -> (AppState, Library, URL, Diagnostics) {
        _ = TestHome.folder
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AutosaveTests-\(UUID().uuidString)"), folder = base.appendingPathComponent("Library")
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let diagnostics = Diagnostics(folder: base.appendingPathComponent("Journal")), drafts = base.appendingPathComponent("Drafts")
        let state = AppState(settings: nil, diagnostics: diagnostics, autosaveDelay: delay, drafts: drafts)
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        return (state, try Library.open(folder), drafts, diagnostics)
    }

    private func openService(_ state: AppState, _ library: Library, _ plan: Plan = Plan(title: "Invented", date: "2026-11-15", items: [])) throws -> URL {
        let url = try library.save(plan)
        state.perform(.openService(url))
        settle(state)
        return url
    }

    private func title(_ url: URL) throws -> String { try Plan.decode(from: Data(contentsOf: url)).title }
    private func words(_ url: URL) throws -> String? { try Song.decode(from: Data(contentsOf: url)).sections[0].lines[0].text["en"] }
    private func edit(_ state: AppState, _ title: String) { state.perform(.setServiceInfo(title: title, date: "2026-11-15")) }

    /// Waits past the autosave delay, then for the saves it asked for.
    private func pause(_ state: AppState, _ seconds: TimeInterval = 0.6) {
        let paused = expectation(description: "pause")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { paused.fulfill() }
        wait(for: [paused], timeout: 10)
        settle(state, turns: 3)
    }

    /// Rule 1: edits in a row are saved once, a pause after the last one.
    func testAnEditedServiceIsSavedOnceAfterAPause() throws {
        let (state, library, _, diagnostics) = try autosaving()
        let url = try openService(state, library)
        edit(state, "First Edit")
        edit(state, "Second Edit")
        settle(state)
        XCTAssertEqual(try title(url), "Invented", "nothing is written before the pause")
        pause(state)
        XCTAssertEqual(try title(url), "Second Edit")
        XCTAssertFalse(state.hasUnsavedServiceChanges)
        let journal = try XCTUnwrap(diagnostics.journal)
        journal.queue.sync {}
        let events = try String(contentsOf: journal.folder.appendingPathComponent("journal.jsonl"), encoding: .utf8)
        XCTAssertEqual(events.components(separatedBy: #""name":"serviceSaved""#).count - 1, 1, "one save for both edits")
    }

    /// Rule 1: the song being edited is saved after a pause.
    func testAnEditedSongIsSavedAfterAPause() throws {
        let (state, library, _, _) = try autosaving()
        let url = try library.save(hymn)
        state.perform(.openLibrarySong(url))
        settle(state)
        state.perform(.setLines(sectionID: "v1", lines: ["Paused invented line"]))
        pause(state)
        XCTAssertEqual(try words(url), "Paused invented line")
    }

    /// Rule 2: leaving the song, for another song or a plan item, saves it at once.
    func testLeavingTheSongSavesItAtOnce() throws {
        let (state, library, _, _) = try autosaving(60)
        let url = try library.save(hymn), other = try library.save(Song(title: "Other Invented Hymn", language: "en", sections: hymn.sections))
        state.perform(.openLibrarySong(url))
        settle(state)
        state.perform(.setLines(sectionID: "v1", lines: ["Left invented line"]))
        state.perform(.openLibrarySong(other))
        settle(state)
        XCTAssertEqual(try words(url), "Left invented line")
        XCTAssertEqual(state.song.title, "Other Invented Hymn")
        state.perform(.setLines(sectionID: "v1", lines: ["Other invented line"]))
        state.perform(.insertPlanItem(PlanItem(id: "a", kind: .song, song: hymn.id), at: 0))
        state.perform(.selectPlanItem(0))
        settle(state)
        XCTAssertEqual(try words(other), "Other invented line")
    }

    /// Rules 2 and 7: before the service is replaced or the app quits, autosave writes at once, so the question is not asked, and the song
    /// edited is written before quitting waits for the writes; a failed write still asks the question.
    func testQuittingSavesAtOnceAndAsksOnlyAfterAFailedWrite() throws {
        let (state, library, _, _) = try autosaving(60)
        let url = try openService(state, library), song = try library.save(hymn), controller = MainWindowController(state: state)
        // Visible, so the controller shows the failed write's alert as a sheet instead of a modal alert that would wait for a click.
        controller.window?.orderFront(nil)
        try XCTSkipUnless(controller.window?.isVisible == true, "the alert would wait for a click")
        addTeardownBlock { controller.window?.attachedSheet.map { controller.window?.endSheet($0) }; controller.close() }
        state.perform(.openLibrarySong(song))
        settle(state)
        state.perform(.setLines(sectionID: "v1", lines: ["Quit invented line"]))
        edit(state, "Edited Invented")
        var asked = 0
        XCTAssertTrue(controller.mayReplaceService(quitting: true) { _ in asked += 1; return .alertThirdButtonReturn })
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(try title(url), "Edited Invented")
        let finished = expectation(description: "writes finished")
        state.finishWrites { XCTAssertTrue($0); finished.fulfill() }
        wait(for: [finished], timeout: 10)
        XCTAssertEqual(try words(song), "Quit invented line")
        try FileManager.default.removeItem(at: library.plansFolder)
        try Data().write(to: library.plansFolder)
        edit(state, "Unwritten Invented")
        XCTAssertFalse(controller.mayReplaceService(quitting: true) { _ in asked += 1; return .alertThirdButtonReturn })
        XCTAssertEqual(asked, 1, "the write failed, so the question is asked")
        XCTAssertTrue(state.hasUnsavedServiceChanges)
    }

    /// Rule 3: Save writes at once, and the autosave pending never writes an older version after a newer one.
    func testSaveWritesAtOnceAndAutosaveNeverWritesAnOlderVersion() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library)
        edit(state, "Saved Invented")
        state.perform(.saveService)
        settle(state)
        XCTAssertEqual(try title(url), "Saved Invented")
        edit(state, "Newer Invented")
        pause(state)
        XCTAssertEqual(try title(url), "Newer Invented")
        pause(state)
        XCTAssertEqual(try title(url), "Newer Invented")
    }

    /// Rule 4: a conflict found by autosave is told once; then pauses write and tell nothing, and only Save says saving is paused.
    func testAnItemInConflictIsNotAutosavedAndOnlySaveSaysSavingIsPaused() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library)
        try Plan(id: state.program.plan.id, title: "Changed Elsewhere", items: []).encoded().write(to: url)
        var alerts: [String] = []
        let watching = state.$alert.compactMap { $0?.title }.sink { alerts.append($0) }
        edit(state, "Edited Invented")
        pause(state)
        XCTAssertEqual(alerts, [Strings.text("The service was changed outside the app.")])
        edit(state, "Refused Invented")
        pause(state)
        XCTAssertEqual(alerts.count, 1, "autosave tells nothing more")
        XCTAssertEqual(try title(url), "Changed Elsewhere")
        state.perform(.saveService)
        XCTAssertEqual(alerts.last, Strings.text("Saving is paused until you resolve the conflict in Prepare."))
        watching.cancel()
    }

    /// Rule 5: a song that does not validate is kept as a draft, not in the library, and the editor says why; once valid it is saved and the draft removed.
    func testASongThatDoesNotValidateIsKeptAsADraftUntilItDoes() throws {
        let (state, library, drafts, _) = try autosaving()
        var song = hymn
        song.sections.append(SongSection(id: "v2", kind: .verse, number: 2, lines: [SongLine(text: ["es": "Línea inventada"])]))
        state.perform(.loadSong(song))
        state.perform(.setLines(sectionID: "v1", lines: ["Edited invented line"]))
        pause(state)
        let draft = drafts.appendingPathComponent("\(song.id.uuidString.lowercased()).song.json")
        XCTAssertEqual(try Data(contentsOf: draft), try state.song.encoded())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.songsFolder.path), [])
        XCTAssertEqual(state.draftSong, song.id)
        XCTAssertNil(state.alert)
        state.perform(.setLines(sectionID: "v2", lines: ["Fixed invented line"]))
        pause(state)
        XCTAssertEqual(try library.songs().songs.map(\.song), [state.song])
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.path))
        XCTAssertNil(state.draftSong)
    }

    /// Rule 6: autosaving the service on air writes it without rebuilding the program or changing the slide on air.
    func testAutosaveNeverChangesWhatIsOnAir() throws {
        let (state, library, _, _) = try autosaving()
        try library.save(hymn)
        let url = try openService(state, library, Plan(title: "Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, song: hymn.id)]))
        state.perform(.nextSlide)
        edit(state, "Edited On Air")
        let (index, slide) = (state.programIndex, state.liveSlide)
        XCTAssertTrue(state.isOnAir)
        var rebuilt = 0
        let watching = state.$program.dropFirst().sink { _ in rebuilt += 1 }
        pause(state)
        XCTAssertEqual(try title(url), "Edited On Air")
        XCTAssertEqual(rebuilt, 0)
        XCTAssertEqual(state.programIndex, index)
        XCTAssertEqual(state.liveSlide, slide)
        watching.cancel()
    }
}
