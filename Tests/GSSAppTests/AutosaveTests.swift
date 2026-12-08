import Combine
import GSSCore
import GSSLibrary
import XCTest
@testable import GSSApp

/// ADR 0013, section 2 (issue #184): the open service and the song being edited save themselves a short pause after the last edit, and at once
/// when the operator leaves them or quits. The pause is the timer firing, or `autosave()`, which is what it runs. Every text here is invented.
@MainActor final class AutosaveTests: XCTestCase {
    private let hymn = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])
    /// The hymn with a part whose line has no words in the song's language, so it does not validate.
    private var invalidHymn: Song {
        var song = hymn
        song.sections.append(SongSection(id: "v2", kind: .verse, number: 2, lines: [SongLine(text: ["es": "Línea inventada"])]))
        return song
    }

    /// A state that autosaves after a minute, never during a test, with a new library, its own journal and drafts folder.
    private func autosaving() throws -> (AppState, Library, URL, Diagnostics) {
        _ = TestHome.folder
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AutosaveTests-\(UUID().uuidString)"), folder = base.appendingPathComponent("Library")
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let diagnostics = Diagnostics(folder: base.appendingPathComponent("Journal")), drafts = base.appendingPathComponent("Drafts")
        let state = AppState(settings: nil, diagnostics: diagnostics, autosaveDelay: 60, drafts: drafts)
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
    private func type(_ state: AppState, _ line: String, in part: String = "v1") { state.perform(.setLines(sectionID: part, lines: [line])) }
    private func draft(_ drafts: URL, _ song: Song) -> URL { drafts.appendingPathComponent("\(song.id.uuidString.lowercased()).song.json") }

    /// The pause ends: the timer, or autosave when none waits, runs, then the saves it asked for.
    private func pause(_ state: AppState) {
        if let timer = state.autosaveTimer { timer.fire() } else { state.autosave() }
        settle(state, turns: 3)
    }

    private func finishWrites(_ state: AppState, _ expected: Bool) {
        let finished = expectation(description: "writes finished")
        state.finishWrites { XCTAssertEqual($0, expected); finished.fulfill() }
        wait(for: [finished], timeout: 10)
    }

    private func alerts(_ state: AppState) -> (AnyCancellable, () -> [String]) {
        var titles: [String] = []
        return (state.$alert.compactMap { $0?.title }.sink { titles.append($0) }, { titles })
    }

    /// Makes the library's Plans folder a file, so writing a service fails.
    private func breakPlans(_ library: Library) throws {
        try? FileManager.default.removeItem(at: library.plansFolder)
        try Data().write(to: library.plansFolder)
    }

    /// Rule 1: each edit starts the wait again, and the timer saves the service once it ends.
    func testEditsInARowWaitForOnePauseThenSaveTheService() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library)
        edit(state, "First Edit")
        let first = try XCTUnwrap(state.autosaveTimer)
        edit(state, "Second Edit")
        XCTAssertFalse(first.isValid, "the second edit starts the wait again")
        settle(state)
        XCTAssertEqual(try title(url), "Invented", "nothing is written before the pause")
        state.autosaveTimer?.fire()
        settle(state, turns: 3)
        XCTAssertEqual(try title(url), "Second Edit")
        XCTAssertFalse(state.hasUnsavedServiceChanges)
        XCTAssertNil(state.autosaveTimer)
    }

    /// Rule 1: the song being edited is saved after a pause.
    func testAnEditedSongIsSavedAfterAPause() throws {
        let (state, library, _, _) = try autosaving()
        let url = try library.save(hymn)
        state.perform(.openLibrarySong(url))
        settle(state)
        type(state, "Paused invented line")
        state.autosaveTimer?.fire()
        settle(state, turns: 3)
        XCTAssertEqual(try words(url), "Paused invented line")
    }

    /// Rule 2: leaving the song, for another song or a plan item, saves it at once.
    func testLeavingTheSongSavesItAtOnce() throws {
        let (state, library, _, _) = try autosaving()
        let url = try library.save(hymn), other = try library.save(Song(title: "Other Invented Hymn", language: "en", sections: hymn.sections))
        state.perform(.openLibrarySong(url))
        settle(state)
        type(state, "Left invented line")
        state.perform(.openLibrarySong(other))
        settle(state)
        XCTAssertEqual(try words(url), "Left invented line")
        XCTAssertEqual(state.song.title, "Other Invented Hymn")
        type(state, "Other invented line")
        state.perform(.insertPlanItem(PlanItem(id: "a", kind: .song, song: hymn.id), at: 0))
        state.perform(.selectPlanItem(0))
        settle(state)
        XCTAssertEqual(try words(other), "Other invented line")
    }

    /// Rule 2: quitting asks nothing and waits for the autosave of the service and the song, with `finishWrites`; no window needs to show.
    func testQuittingSavesAtOnceWithoutTheQuestion() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library), song = try library.save(hymn), controller = MainWindowController(state: state)
        addTeardownBlock { controller.close() }
        state.perform(.openLibrarySong(song))
        settle(state)
        type(state, "Quit invented line")
        edit(state, "Edited Invented")
        var asked = 0
        XCTAssertTrue(controller.mayReplaceService(quitting: true) { _ in asked += 1; return .alertThirdButtonReturn })
        XCTAssertEqual(asked, 0)
        finishWrites(state, true)
        XCTAssertEqual(try title(url), "Edited Invented")
        XCTAssertEqual(try words(song), "Quit invented line")
    }

    /// Rule 7 and R4-001: a write that fails while quitting stops the quit with its alert; once autosave is failing, the question asks instead.
    func testAFailedWriteStopsTheQuitAndThenTheQuestionAsks() throws {
        let (state, library, _, _) = try autosaving()
        _ = try openService(state, library)
        try breakPlans(library)
        edit(state, "Unwritten Invented")
        XCTAssertTrue(state.autosave(), "quitting waits for the write instead of asking")
        finishWrites(state, false)
        XCTAssertEqual(state.alert?.title, Strings.text("The service could not be saved."))
        XCTAssertFalse(state.autosave(), "autosave is failing, so the question asks")
        XCTAssertEqual(ServiceFile.questions(unsaved: state.hasUnsavedServiceChanges, onAir: false, quitting: true), [.saveChanges])
    }

    /// R4-001: replacing the service asks the question without waiting for a write first, and Don't Save is kept even when the pause ends while
    /// the other service opens.
    func testReplacingTheServiceAsksWithoutWaitingAndKeepsDontSave() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library), other = try library.save(Plan(title: "Other Invented", date: "2026-11-16", items: []))
        let controller = MainWindowController(state: state)
        addTeardownBlock { controller.close() }
        edit(state, "Not Kept")
        var asked = 0
        XCTAssertTrue(controller.mayReplaceService { _ in asked += 1; return .alertSecondButtonReturn })
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(try title(url), "Invented", "nothing was written before the question")
        state.perform(.openService(other))
        pause(state)
        XCTAssertEqual(try title(url), "Invented")
        XCTAssertEqual(state.program.plan.title, "Other Invented")
    }

    /// B1: the pause ending while the question is open never writes the service before Don't Save.
    func testThePauseEndingDuringTheQuestionKeepsDontSave() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library), controller = MainWindowController(state: state)
        addTeardownBlock { controller.close() }
        edit(state, "Not Kept")
        XCTAssertTrue(controller.mayReplaceService { _ in state.autosaveTimer?.fire(); return .alertSecondButtonReturn })
        state.perform(.newService)
        settle(state, turns: 4)
        XCTAssertEqual(try title(url), "Invented")
    }

    /// B1: the timer runs in the modal run loop of the question too, and still writes nothing before Don't Save.
    func testTheModalRunLoopNeverAutosavesBeforeDontSave() throws {
        _ = TestHome.folder
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("AutosaveTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let state = AppState(settings: nil, diagnostics: Diagnostics(folder: base.appendingPathComponent("Journal")), autosaveDelay: 0.1, drafts: base.appendingPathComponent("Drafts"))
        state.perform(.chooseLibraryFolder(base.appendingPathComponent("Library"))); settle(state)
        let url = try openService(state, try Library.open(base.appendingPathComponent("Library"))), controller = MainWindowController(state: state)
        addTeardownBlock { controller.close() }
        edit(state, "Not Kept")
        XCTAssertTrue(controller.mayReplaceService { _ in
            let end = Date().addingTimeInterval(0.6)
            while Date() < end { RunLoop.main.run(mode: .modalPanel, before: end) }
            return .alertSecondButtonReturn
        })
        state.perform(.newService); settle(state, turns: 4)
        XCTAssertEqual(try title(url), "Invented")
    }

    /// Don't Save on quit is kept while quitting waits for the writes, even when a retry of a failed autosave runs then; a quit that is cancelled
    /// autosaves again.
    func testDontSaveOnQuitIsKeptWhileQuittingWaits() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library), song = try library.save(hymn), controller = MainWindowController(state: state)
        // Visible, so the alerts of the failed autosaves are sheets instead of modal alerts that would wait for a click.
        controller.showWindow(nil)
        try XCTSkipUnless(controller.window?.isVisible == true, "the alerts would wait for a click")
        addTeardownBlock { while let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }; controller.close() }
        state.perform(.openLibrarySong(song))
        settle(state)
        let folders = [library.plansFolder, library.songsFolder]
        for folder in folders { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path) }
        addTeardownBlock { for folder in folders { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) } }
        edit(state, "Not Kept")
        type(state, "Unwritten invented line")
        pause(state)
        XCTAssertNotNil(state.autosaveTimer, "a retry waits")
        var asked = 0
        XCTAssertTrue(controller.mayReplaceService(quitting: true) { _ in asked += 1; return .alertSecondButtonReturn })
        XCTAssertEqual(asked, 1, "the service's autosave fails, so the question asks")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.plansFolder.path)
        let finished = expectation(description: "writes finished")
        var written: Bool?
        state.finishWrites { written = $0; finished.fulfill() }
        // What a retry timer runs, while quitting waits.
        state.autosave(retrying: true)
        wait(for: [finished], timeout: 10)
        settle(state, turns: 3)
        XCTAssertEqual(written, true)
        XCTAssertEqual(try title(url), "Invented", "Don't Save is kept")
        // The owner's rule: Don't Save holds while the app stays open after a cancelled quit, until the service is edited again.
        state.resumeAutosave()
        pause(state)
        XCTAssertEqual(try title(url), "Invented", "Don't Save still holds after a cancelled quit")
        edit(state, "Kept Later")
        pause(state)
        XCTAssertEqual(try title(url), "Kept Later", "a later edit autosaves again")
    }

    /// B1: Cancel keeps the service and its changes, so autosave waits to write them again.
    func testCancellingTheQuestionAutosavesLater() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library), controller = MainWindowController(state: state)
        addTeardownBlock { controller.close() }
        edit(state, "Kept Later")
        XCTAssertFalse(controller.mayReplaceService { _ in state.autosaveTimer?.fire(); return .alertThirdButtonReturn })
        state.autosaveTimer?.fire()
        settle(state, turns: 3)
        XCTAssertEqual(try title(url), "Kept Later")
    }

    /// B2: Save of a song that does not validate fails, and the song still goes to its draft at the pause.
    func testSaveOnASongThatDoesNotValidateStillKeepsItsDraft() throws {
        let (state, _, drafts, _) = try autosaving()
        state.perform(.loadSong(invalidHymn)); type(state, "Edited invented line")
        state.perform(.saveSong); settle(state, turns: 3)
        pause(state)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draft(drafts, hymn).path))
    }

    /// B3: quitting while the service's autosave fails asks the question, and still writes the pending draft.
    func testQuittingWhileAutosaveFailsStillWritesThePendingDraft() throws {
        let (state, library, drafts, _) = try autosaving()
        _ = try openService(state, library); try breakPlans(library)
        edit(state, "Unwritten"); pause(state)
        state.perform(.loadSong(invalidHymn)); type(state, "Quit invented line")
        _ = state.autosave()
        finishWrites(state, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draft(drafts, hymn).path))
    }

    /// A1: a song saved while the service's autosave keeps failing does not end the service's run of failures, so it is not told again.
    func testEachKindHasItsOwnRunOfFailures() throws {
        let (state, library, _, _) = try autosaving()
        state.perform(.newService)
        let song = try library.save(hymn)
        state.perform(.openLibrarySong(song)); settle(state)
        // Read-only, so only services fail to be written.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: library.plansFolder.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.plansFolder.path) }
        let (watching, titles) = alerts(state)
        edit(state, "One"); pause(state)
        type(state, "Saved invented line"); edit(state, "Two"); pause(state)
        XCTAssertEqual(try words(song), "Saved invented line")
        XCTAssertEqual(titles(), [Strings.text("The service could not be saved.")])
        watching.cancel()
    }

    /// R4-002: a write that keeps failing is told once, journaled each time and tried again later each time; after a write that works, a new
    /// failure is told again. Save still tells every failure.
    func testAFailingAutosaveIsToldOncePerRunAndTriedAgainLater() throws {
        let (state, library, _, diagnostics) = try autosaving()
        state.perform(.newService)
        settle(state)
        try breakPlans(library)
        let (watching, titles) = alerts(state)
        for name in ["One", "Two", "Three"] { edit(state, name); pause(state) }
        XCTAssertEqual(titles(), [Strings.text("The service could not be saved.")])
        XCTAssertGreaterThan(state.autosaveTimer?.fireDate.timeIntervalSinceNow ?? 0, 400, "tried again after a wait doubled for each failure")
        let journal = try XCTUnwrap(diagnostics.journal)
        journal.queue.sync {}
        XCTAssertEqual(try String(contentsOf: journal.folder.appendingPathComponent("journal.jsonl"), encoding: .utf8).components(separatedBy: #""name":"failed""#).count - 1, 3)
        try FileManager.default.removeItem(at: library.plansFolder)
        pause(state)
        XCTAssertFalse(state.hasUnsavedServiceChanges)
        XCTAssertEqual(try library.plans().plans.map(\.plan.title), ["Three"])
        try breakPlans(library)
        edit(state, "Four")
        pause(state)
        XCTAssertEqual(titles().count, 2, "a new run of failures is told again")
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertEqual(titles().count, 3, "Save tells its failure")
        watching.cancel()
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
    func testAServiceInConflictIsNotAutosavedAndOnlySaveSaysSavingIsPaused() throws {
        let (state, library, _, _) = try autosaving()
        let url = try openService(state, library)
        try Plan(id: state.program.plan.id, title: "Changed Elsewhere", items: []).encoded().write(to: url)
        let (watching, titles) = alerts(state)
        edit(state, "Edited Invented")
        pause(state)
        XCTAssertEqual(titles(), [Strings.text("The service was changed outside the app.")])
        edit(state, "Refused Invented")
        pause(state)
        XCTAssertEqual(titles().count, 1, "autosave tells nothing more")
        XCTAssertEqual(try title(url), "Changed Elsewhere")
        state.perform(.saveService)
        XCTAssertEqual(titles().last, Strings.text("Saving is paused until you resolve the conflict in Prepare."))
        watching.cancel()
    }

    /// Rule 4: a song edited after its save was asked for, which then finds a conflict, is not autosaved and tells nothing more.
    func testASongInConflictIsNotAutosaved() throws {
        let (state, library, _, _) = try autosaving()
        let url = try library.save(hymn)
        state.perform(.openLibrarySong(url))
        settle(state)
        let outside = try Song(id: hymn.id, title: "Changed Elsewhere", language: "en", sections: hymn.sections).encoded()
        try outside.write(to: url)
        let (watching, titles) = alerts(state)
        type(state, "First invented line")
        state.autosave()
        type(state, "Second invented line")
        settle(state, turns: 3)
        XCTAssertEqual(titles(), [Strings.text("The song was changed outside the app.")])
        pause(state)
        XCTAssertEqual(titles().count, 1)
        XCTAssertEqual(try Data(contentsOf: url), outside)
        watching.cancel()
    }

    /// Rule 5: a song that does not validate is kept as a draft, not in the library, and the editor says why; once valid it is saved and the draft removed.
    func testASongThatDoesNotValidateIsKeptAsADraftUntilItDoes() throws {
        let (state, library, drafts, _) = try autosaving()
        state.perform(.loadSong(invalidHymn))
        type(state, "Edited invented line")
        pause(state)
        let draft = draft(drafts, hymn)
        XCTAssertEqual(try Data(contentsOf: draft), try state.song.encoded())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.songsFolder.path), [])
        XCTAssertEqual(state.draftSong?.id, hymn.id)
        XCTAssertEqual(state.draftSong?.kept, true)
        XCTAssertNil(state.alert)
        type(state, "Fixed invented line", in: "v2")
        pause(state)
        XCTAssertEqual(try library.songs().songs.map(\.song), [state.song])
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.path))
        XCTAssertNil(state.draftSong)
    }

    /// R4-003: a draft that cannot be written is not said to be kept; the editor says so and the failure is told once.
    func testADraftThatCannotBeWrittenIsNotSaidToBeKept() throws {
        let (state, _, drafts, _) = try autosaving()
        try Data().write(to: drafts)
        let (watching, titles) = alerts(state)
        state.perform(.loadSong(invalidHymn))
        type(state, "Edited invented line")
        pause(state)
        XCTAssertEqual(state.draftSong?.id, hymn.id)
        XCTAssertEqual(state.draftSong?.kept, false)
        type(state, "Edited again invented line")
        pause(state)
        XCTAssertEqual(titles(), [Strings.text("This song is not valid and could not be kept as a draft.")])
        watching.cancel()
    }

    /// R1-001: a save of an older valid version, asked for before a newer draft, never removes that draft.
    func testAnOlderSaveNeverRemovesANewerDraft() throws {
        let (state, library, drafts, _) = try autosaving()
        state.perform(.loadSong(hymn))
        type(state, "Valid invented line")
        state.fileQueue.suspend()
        state.perform(.loadSong(invalidHymn))
        type(state, "Invalid invented line")
        let newer = state.song
        state.autosave()
        state.perform(.loadSong(Song(title: "Other Invented Hymn", language: "en", sections: hymn.sections)))
        state.fileQueue.resume()
        settle(state, turns: 4)
        XCTAssertEqual(try Data(contentsOf: draft(drafts, hymn)), try newer.encoded())
        XCTAssertEqual(try library.songs().songs.map { $0.song.sections[0].lines[0].text["en"] }, ["Valid invented line"])
    }

    /// R3: quitting waits for the draft of a song that does not validate.
    func testQuittingWaitsForTheDraft() throws {
        let (state, _, drafts, _) = try autosaving()
        state.perform(.loadSong(invalidHymn))
        type(state, "Quit invented line")
        XCTAssertFalse(state.autosave())
        finishWrites(state, true)
        XCTAssertEqual(try Data(contentsOf: draft(drafts, hymn)), try state.song.encoded())
    }

    /// R3: the draft mark goes once another version of the song, or another song, is prepared.
    func testTheDraftMarkGoesWhenAnotherSongOrVersionIsPrepared() throws {
        let (state, library, _, _) = try autosaving()
        let url = try library.save(hymn)
        state.perform(.loadSong(invalidHymn))
        type(state, "Edited invented line")
        pause(state)
        XCTAssertEqual(state.draftSong?.id, hymn.id)
        state.perform(.openLibrarySong(url))
        settle(state)
        XCTAssertNil(state.draftSong, "the valid version from disk is not a draft")
        state.perform(.loadSong(invalidHymn))
        type(state, "Edited invented line")
        pause(state)
        state.perform(.loadSong(Song(title: "Other Invented Hymn", language: "en", sections: invalidHymn.sections)))
        XCTAssertNil(state.draftSong, "another song is not marked until it is drafted")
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
