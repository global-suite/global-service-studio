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

    private func watching(_ watches: Bool = false, at path: String = "Library") throws -> (AppState, Library, Diagnostics) {
        _ = TestHome.folder
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryWatchingTests-\(UUID().uuidString)"), folder = base.appendingPathComponent(path)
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

    private func changed(_ state: AppState, _ change: LibraryChange, in folder: URL? = nil) {
        state.libraryChanged(change, in: folder ?? state.libraryFolder)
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
        XCTAssertTrue(try journal(diagnostics).contains(#""activity":"files=1","name":"libraryRescanned""#), "the service; its song is unchanged")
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

    /// The alerts published, counted.
    private func alerts(_ state: AppState) -> (AnyCancellable, () -> Int) {
        var count = 0
        return (state.$alert.compactMap { $0 }.sink { _ in count += 1 }, { count })
    }

    /// R3-001: an external change of the service on air, or of a song of it, is told once, never over another alert showing; a new change once more.
    func testAChangeOnAirIsToldOnceAndNeverOverAnotherAlert() throws {
        let (state, library, _) = try watching()
        let songURL = try library.save(hymn)
        let url = try openService(state, library, Plan(title: "Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, song: hymn.id)]))
        state.perform(.nextSlide)
        let (watching, count) = alerts(state)
        _ = try outside(state, title: "Changed Elsewhere", url)
        for _ in 0..<3 { changed(state, .files([url])) }
        XCTAssertEqual(count(), 1, "the same bytes again tell nothing")
        _ = try outside(state, title: "Changed Again", url)
        changed(state, .files([url]))
        XCTAssertEqual(count(), 1, "never over the alert showing")
        state.alertClosed(try XCTUnwrap(state.alert))
        changed(state, .files([url]))
        XCTAssertEqual(count(), 2, "a change not told yet, once the alert is closed")
        state.alertClosed(try XCTUnwrap(state.alert))
        try Song(id: hymn.id, title: "Changed Elsewhere", language: "en", sections: hymn.sections).encoded().write(to: songURL)
        for _ in 0..<2 { changed(state, .files([songURL])) }
        XCTAssertEqual(count(), 3, "a song of the service on air, once")
        XCTAssertEqual(state.program.songs[hymn.id], hymn)
        watching.cancel()
    }

    /// R3-002: a rescan checks only the files the app read; songs it never read are not changes.
    func testARescanChecksOnlyTheFilesTheAppRead() throws {
        let (state, library, diagnostics) = try watching()
        for number in 1...5 { try library.save(Song(title: "Unread Invented \(number)", language: "en", sections: hymn.sections)) }
        changed(state, .rescan)
        XCTAssertTrue(try journal(diagnostics).contains(#""activity":"files=0","name":"libraryRescanned""#))
    }

    /// R1-001: a copy a sync tool made of a song of the program, holding its id, only lists the library again; the file read reloads it.
    func testASyncDuplicateNeverReplacesTheProgramsVersion() throws {
        let (state, library, diagnostics) = try watching()
        let songURL = try library.save(hymn)
        _ = try openService(state, library, Plan(title: "Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, song: hymn.id)]))
        let duplicate = library.songsFolder.appendingPathComponent("Invented Hymn 2.song.json")
        try Song(id: hymn.id, title: "Synced Duplicate", language: "en", sections: hymn.sections).encoded().write(to: duplicate)
        changed(state, .files([duplicate]))
        XCTAssertEqual(state.program.songs[hymn.id], hymn)
        XCTAssertTrue(try journal(diagnostics).contains(#""activity":"files=0","name":"libraryChanged""#), "the lists are read again")
        try Song(id: hymn.id, title: "Changed Elsewhere", language: "en", sections: hymn.sections).encoded().write(to: songURL)
        changed(state, .files([songURL]))
        XCTAssertEqual(state.program.songs[hymn.id]?.title, "Changed Elsewhere")
    }

    /// R3-003: a presentation has no unsaved state: Scaling writes its file at once, so a change made after it reloads it, never a conflict.
    func testAPresentationIsReloadedAfterItsScalingIsWritten() throws {
        let (state, library, _) = try watching()
        let media = MediaReference(path: "Media/a.png", sha256: String(repeating: "0", count: 64))
        let image = PresentationElement(id: "e1", kind: .image, frame: ThemeFrame(x: 0, y: 0, width: 1, height: 1), media: media, scaling: .fit)
        let deck = Presentation(title: "Invented Deck", slides: [PresentationSlide(id: "s1", elements: [image])])
        let deckURL = try library.save(deck)
        _ = try openService(state, library, Plan(title: "Deck Service", date: "2026-11-15", items: [PlanItem(id: "p1", kind: .presentation, presentation: deck.id)]))
        state.perform(.setPresentationScaling(id: deck.id, .fill))
        settle(state, turns: 3)
        var changed = try library.loadPresentation(at: deckURL)
        XCTAssertEqual(changed.slides[0].elements[0].scaling, .fill, "written at once")
        changed.title = "Changed Elsewhere"
        try changed.encoded().write(to: deckURL)
        self.changed(state, .files([deckURL]))
        XCTAssertEqual(state.program.presentations[deck.id], changed)
        XCTAssertTrue(state.conflicts.isEmpty)
    }

    /// R3-004: a change made elsewhere while the open song has edits that do not validate is told once, and its save, once valid, is a conflict.
    func testAChangeWhileTheSongDoesNotValidateBecomesAConflictOnceValid() throws {
        let (state, library, _) = try watching()
        var song = hymn
        song.sections[0].lines[0].chords = [SongChord(at: 10, chord: "G")]
        let url = try library.save(song)
        state.perform(.openLibrarySong(url))
        settle(state)
        state.perform(.setLines(sectionID: "v1", lines: ["Short"]))
        XCTAssertNil(try? state.song.validate(), "the chord is past the words")
        let (watching, count) = alerts(state)
        let outside = try Song(id: song.id, title: "Changed Elsewhere", language: "en", sections: song.sections).encoded()
        try outside.write(to: url)
        for _ in 0..<2 { changed(state, .files([url])) }
        XCTAssertEqual(count(), 1)
        XCTAssertEqual(state.alert?.title, Strings.text("The song was changed outside the app."))
        state.perform(.setLines(sectionID: "v1", lines: ["Long enough invented line"]))
        state.perform(.saveSong)
        settle(state, turns: 3)
        XCTAssertEqual(try Data(contentsOf: url), outside)
        XCTAssertEqual(state.conflicts[song.id].map { try? Song.decode(from: Data(contentsOf: $0.copy)) }, state.song)
        watching.cancel()
    }

    /// R3-006: a report from the folder that was the library before another was chosen is ignored.
    func testAReportFromThePreviousFolderIsIgnored() throws {
        let (state, library, diagnostics) = try watching()
        let url = try openService(state, library)
        state.perform(.chooseLibraryFolder(library.folder.deletingLastPathComponent().appendingPathComponent("Other")))
        settle(state)
        _ = try outside(state, title: "Changed Elsewhere", url)
        changed(state, .files([url]), in: library.folder)
        changed(state, .rescan, in: library.folder)
        changed(state, .files([url]))
        XCTAssertEqual(state.program.plan.title, "Invented")
        let events = try journal(diagnostics)
        XCTAssertFalse(events.contains("libraryChanged") || events.contains("libraryRescanned"), events)
    }

    /// R3-007: media is found by its path in the library, not by a folder named Media above it.
    func testMediaIsFoundByItsPathInTheLibrary() throws {
        let (state, library, _) = try watching(at: "Media/Library")
        let image = library.folder.appendingPathComponent("Media/invented.png")
        try Data("invented image".utf8).write(to: image)
        changed(state, .files([library.songsFolder.appendingPathComponent("unread.song.json")]))
        state.mediaQueue.sync {}
        settle(state)
        XCTAssertEqual(state.mediaFiles, [], "a song is not media")
        changed(state, .files([image]))
        state.mediaQueue.sync {}
        settle(state)
        XCTAssertEqual(state.mediaFiles.map(\.path), ["Media/invented.png"])
    }

    /// B1: an invalid song autosave kept as a draft still has edits, so a change elsewhere never replaces it.
    func testAnInvalidSongKeptAsADraftIsNotReplacedByAChangeElsewhere() throws {
        _ = TestHome.folder
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryWatchingTests-\(UUID().uuidString)"), folder = base.appendingPathComponent("Library")
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let state = AppState(settings: nil, diagnostics: Diagnostics(folder: base.appendingPathComponent("Journal")), autosaveDelay: 60, drafts: base.appendingPathComponent("Drafts"))
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        var song = hymn
        song.sections[0].lines[0].chords = [SongChord(at: 10, chord: "G")]
        let url = try Library.open(folder).save(song)
        state.perform(.openLibrarySong(url))
        settle(state)
        state.perform(.setLines(sectionID: "v1", lines: ["Short"]))
        state.autosave()
        settle(state, turns: 3)
        try Song(id: song.id, title: "Changed Elsewhere", language: "en", sections: song.sections).encoded().write(to: url)
        changed(state, .files([url]))
        XCTAssertEqual(state.song.sections[0].lines[0].text["en"], "Short")
        XCTAssertNotEqual(state.song.title, "Changed Elsewhere")
    }

    /// B2: a Save asked for after a change elsewhere was reported, before it is applied, still has the edit: it goes to a conflict copy.
    func testASaveRacingAChangeElsewhereNeverLosesTheEdit() throws {
        let (state, library, _) = try watching()
        let url = try library.save(hymn)
        state.perform(.openLibrarySong(url))
        settle(state)
        state.perform(.setLines(sectionID: "v1", lines: ["Edited invented line"]))
        try Song(id: hymn.id, title: "Changed Elsewhere", language: "en", sections: hymn.sections).encoded().write(to: url)
        state.libraryChanged(.files([url]), in: state.libraryFolder)
        state.perform(.saveSong)
        settle(state, turns: 6)
        let copy = state.conflicts[hymn.id].flatMap { try? Song.decode(from: Data(contentsOf: $0.copy)) }
        XCTAssertEqual(copy?.sections[0].lines[0].text["en"], "Edited invented line", "the edit goes to a conflict copy")
        XCTAssertEqual(state.song.sections[0].lines[0].text["en"], "Edited invented line")
    }

    /// B2, for the service: its edits count until its save is written, so a Save racing a change elsewhere goes to a conflict copy.
    func testAServiceSaveRacingAChangeElsewhereNeverLosesTheEdit() throws {
        let (state, library, _) = try watching()
        let url = try openService(state, library)
        edit(state, "Edited Invented")
        _ = try outside(state, title: "Changed Elsewhere", url)
        state.libraryChanged(.files([url]), in: state.libraryFolder)
        state.perform(.saveService)
        settle(state, turns: 6)
        XCTAssertEqual(state.program.plan.title, "Edited Invented")
        XCTAssertEqual(try state.conflicts[state.program.plan.id].map { try library.loadPlan(at: $0.copy).title }, "Edited Invented")
    }

    /// Don't Save discards the edits of the service, so a change elsewhere reloads it, as reopening it would.
    func testAServiceWhoseEditsWereDiscardedIsReloaded() throws {
        let (state, library, _) = try watching()
        let url = try openService(state, library)
        edit(state, "Discarded Invented")
        state.discardsService = true
        _ = try outside(state, title: "Changed Elsewhere", url)
        changed(state, .files([url]))
        XCTAssertEqual(state.program.plan.title, "Changed Elsewhere")
        XCTAssertTrue(state.conflicts.isEmpty)
    }

    /// A save that finds a conflict while the service is on air never replaces another alert showing; the conflict is still listed.
    func testAConflictOnAirNeverReplacesAnotherAlert() throws {
        let (state, library, _) = try watching()
        try library.save(hymn)
        let url = try openService(state, library, Plan(title: "Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, song: hymn.id)]))
        state.perform(.nextSlide)
        _ = try outside(state, title: "Changed Elsewhere", url)
        changed(state, .files([url]))
        let told = try XCTUnwrap(state.alert)
        edit(state, "Edited On Air")
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertNotNil(state.conflicts[state.program.plan.id])
        XCTAssertEqual(state.alert, told)
    }
}

