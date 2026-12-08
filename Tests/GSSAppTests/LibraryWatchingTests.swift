import Combine
import GSSCore
import GSSLibrary
import XCTest
@testable import GSSApp

/// ADR 0013, section 3, and ADR 0007, rules 2 and 4 (issue #184): an item changed on disk with no unsaved edits is reloaded, one with edits
/// becomes a conflict, the app's own writes are ignored, and the slide on air never changes. Changes are delivered as FSEvents reports them.
/// Every text here is invented.
@MainActor final class LibraryWatchingTests: XCTestCase {
    private let hymn = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])

    private func watching(_ watches: Bool = false) throws -> (AppState, Library, Diagnostics) {
        _ = TestHome.folder
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryWatchingTests-\(UUID().uuidString)"), folder = base.appendingPathComponent("Library")
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let diagnostics = Diagnostics(folder: base.appendingPathComponent("Journal")), state = AppState(settings: nil, diagnostics: diagnostics, watchesLibrary: watches)
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        return (state, try Library.open(folder), diagnostics)
    }

    private func openService(_ state: AppState, _ library: Library, _ plan: Plan = Plan(title: "Invented", date: "2026-11-15", items: [])) throws -> URL {
        let url = try library.save(plan)
        state.perform(.openService(url))
        settle(state)
        return url
    }

    private func outside(_ state: AppState, title: String, _ url: URL) throws -> Data {
        let data = try Plan(id: state.program.plan.id, title: title, date: "2026-11-15", items: state.program.plan.items).encoded()
        try data.write(to: url)
        return data
    }

    private func changed(_ state: AppState, _ change: LibraryChange) {
        state.libraryChanged(change)
        settle(state, turns: 4)
    }

    private func edit(_ state: AppState, _ title: String) { state.perform(.setServiceInfo(title: title, date: "2026-11-15")) }

    private func journal(_ diagnostics: Diagnostics) throws -> String {
        let journal = try XCTUnwrap(diagnostics.journal)
        journal.queue.sync {}
        return (try? String(contentsOf: journal.folder.appendingPathComponent("journal.jsonl"), encoding: .utf8)) ?? ""
    }

    /// Rules 2 and 9: the app's own write is ignored; a change made elsewhere reloads the service, journaled by its count only, and is recorded,
    /// so the next save writes over it.
    func testAServiceChangedOutsideIsReloadedButTheAppsOwnWriteIsIgnored() throws {
        let (state, library, diagnostics) = try watching()
        let url = try openService(state, library)
        edit(state, "Saved Invented")
        state.perform(.saveService)
        settle(state, turns: 3)
        changed(state, .files([url]))
        XCTAssertFalse(try journal(diagnostics).contains("libraryChanged"), "the app's own write")
        _ = try outside(state, title: "Changed Elsewhere", url)
        changed(state, .files([url]))
        XCTAssertEqual(state.program.plan.title, "Changed Elsewhere")
        XCTAssertFalse(state.hasUnsavedServiceChanges)
        let events = try journal(diagnostics)
        XCTAssertTrue(events.contains(#""activity":"files=1","name":"libraryChanged""#), events)
        XCTAssertFalse(events.contains("Changed Elsewhere") || events.contains(url.lastPathComponent), "no title or path")
        edit(state, "Edited After Reload")
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertNil(state.alert, "no conflict")
        XCTAssertEqual(try library.loadPlan(at: url).title, "Edited After Reload")
    }

    /// Rule 4: a service with unsaved edits changed elsewhere is not reloaded; the app's version goes to a conflict copy.
    func testAServiceWithUnsavedEditsBecomesAConflict() throws {
        let (state, library, _) = try watching()
        let url = try openService(state, library)
        edit(state, "Edited Invented")
        let bytes = try outside(state, title: "Changed Elsewhere", url)
        changed(state, .files([url]))
        XCTAssertEqual(state.program.plan.title, "Edited Invented")
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let conflict = try XCTUnwrap(state.conflicts[state.program.plan.id])
        XCTAssertEqual(try library.loadPlan(at: conflict.copy), state.program.plan)
        XCTAssertEqual(state.alert?.title, Strings.text("The service was changed outside the app."))
    }

    /// Rules 3 and 4: the prepared song is reloaded without edits; with edits, it becomes a conflict.
    func testThePreparedSongIsReloadedOrBecomesAConflict() throws {
        let (state, library, _) = try watching()
        let url = try library.save(hymn)
        state.perform(.openLibrarySong(url))
        settle(state)
        try Song(id: hymn.id, title: "Changed Elsewhere", language: "en", sections: hymn.sections).encoded().write(to: url)
        changed(state, .files([url]))
        XCTAssertEqual(state.song.title, "Changed Elsewhere")
        state.perform(.setLines(sectionID: "v1", lines: ["Edited invented line"]))
        let bytes = try Song(id: hymn.id, title: "Changed Again", language: "en", sections: hymn.sections).encoded()
        try bytes.write(to: url)
        changed(state, .files([url]))
        XCTAssertEqual(state.song.sections[0].lines[0].text["en"], "Edited invented line")
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(state.conflicts[hymn.id].map { try? Song.decode(from: Data(contentsOf: $0.copy)) }, state.song)
    }

    /// Rule 5: a deleted service stays open and leaves the list; its next save, with or without edits when it was deleted, goes to a copy.
    func testADeletedServiceStaysOpenAndIsSavedToACopy() throws {
        let (state, library, _) = try watching()
        let url = try openService(state, library)
        state.loadPlans()
        settle(state)
        XCTAssertEqual(state.libraryPlans?.plans.count, 1)
        try FileManager.default.removeItem(at: url)
        changed(state, .files([url]))
        XCTAssertEqual(state.program.plan.title, "Invented")
        XCTAssertEqual(state.libraryPlans?.plans.count, 0)
        XCTAssertTrue(state.conflicts.isEmpty, "nothing unsaved")
        edit(state, "Edited Invented")
        changed(state, .files([url]))
        XCTAssertEqual(try state.conflicts[state.program.plan.id].map { try library.loadPlan(at: $0.copy) }, state.program.plan)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// Rule 8: a change to the service on air, or to a song of it, never changes the program or the slide on air.
    func testAChangeToTheServiceOnAirNeverChangesTheSlideOnAir() throws {
        let (state, library, _) = try watching()
        let songURL = try library.save(hymn)
        let url = try openService(state, library, Plan(title: "Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, song: hymn.id)]))
        state.perform(.nextSlide)
        let (index, slide, program) = (state.programIndex, state.liveSlide, state.program)
        var rebuilt = 0
        let watching = state.$program.dropFirst().sink { _ in rebuilt += 1 }
        _ = try outside(state, title: "Changed Elsewhere", url)
        try Song(id: hymn.id, title: "Changed Elsewhere", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Changed line"])])])
            .encoded().write(to: songURL)
        changed(state, .files([url, songURL]))
        XCTAssertEqual(rebuilt, 0)
        XCTAssertEqual(state.program, program)
        XCTAssertEqual(state.programIndex, index)
        XCTAssertEqual(state.liveSlide, slide)
        XCTAssertEqual(state.alert?.title, Strings.text("Open the service again once it is off air to see the version kept."))
        watching.cancel()
    }

    /// Rules 3 and 6: a song of the program off air is reloaded; a rescan re-checks the open service and is journaled by count only.
    func testARescanReloadsTheOpenServiceAndItsSongs() throws {
        let (state, library, diagnostics) = try watching()
        let songURL = try library.save(hymn)
        let url = try openService(state, library, Plan(title: "Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, song: hymn.id)]))
        _ = try outside(state, title: "Changed Elsewhere", url)
        changed(state, .rescan)
        XCTAssertEqual(state.program.plan.title, "Changed Elsewhere")
        XCTAssertTrue(try journal(diagnostics).contains(#""activity":"files=2","name":"libraryRescanned""#), "the service and its song, never read before")
        try Song(id: hymn.id, title: "Changed Elsewhere", language: "en", sections: hymn.sections).encoded().write(to: songURL)
        changed(state, .files([songURL]))
        XCTAssertEqual(state.program.songs[hymn.id]?.title, "Changed Elsewhere")
    }

    /// Rules 3 and 7: other items and media changed on disk refresh the lists.
    func testOtherItemsAndMediaRefreshTheLists() throws {
        let (state, library, _) = try watching()
        let url = try library.save(Plan(title: "Other Invented", date: "2026-11-16", items: []))
        let image = library.folder.appendingPathComponent("Media/invented.png")
        try Data("invented image".utf8).write(to: image)
        changed(state, .files([url, image]))
        state.mediaQueue.sync {}
        settle(state)
        XCTAssertEqual(state.libraryPlans?.plans.map(\.plan.title), ["Other Invented"])
        XCTAssertEqual(state.mediaFiles.map(\.path), ["Media/invented.png"])
    }

    /// Rule 1: the folder is watched with FSEvents while open and again when another one is chosen; a change made there reaches the app.
    func testWatchingFollowsTheLibraryFolder() throws {
        let (state, _, _) = try watching(true)
        let other = state.libraryFolder.deletingLastPathComponent().appendingPathComponent("Other")
        XCTAssertEqual(state.watcher?.folder, state.libraryFolder)
        state.perform(.chooseLibraryFolder(other))
        settle(state)
        XCTAssertEqual(state.watcher?.folder, other)
        let url = try openService(state, try Library.open(other))
        _ = try outside(state, title: "Changed Elsewhere", url)
        let reloaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { state.program.plan.title == "Changed Elsewhere" } }, object: nil)
        wait(for: [reloaded], timeout: 10)
    }
}
