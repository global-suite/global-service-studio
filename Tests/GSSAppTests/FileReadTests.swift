import GSSCore
import GSSLibrary
import XCTest
@testable import GSSApp

extension XCTestCase {
    /// Waits until every file read `state` started has run on its file queue and its result has been applied on the main actor.
    @MainActor func settle(_ state: AppState) {
        state.fileQueue.sync {}
        let applied = expectation(description: "file reads applied")
        DispatchQueue.main.async { applied.fulfill() }
        wait(for: [applied], timeout: 10)
    }
}

/// Songs, presentations and services are read off the main thread (ADR 0012, rule 3; issue #164); every text here is invented.
@MainActor final class FileReadTests: XCTestCase {
    private let hymn = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])
    private let other = Song(title: "Other Invented", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Other line"])])])

    private func stateWithLibrary() throws -> (AppState, Library) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FileReadTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState()
        state.perform(.chooseLibraryFolder(folder))
        return (state, try Library.open(folder))
    }

    func testSongCommandsReturnBeforeTheFileIsReadAndApplyItAfterwards() throws {
        let (state, library) = try stateWithLibrary()
        let url = try library.save(hymn), sample = state.song, items = state.program.plan.items
        state.fileQueue.suspend()
        state.perform(.openLibrarySong(url))
        state.perform(.addToService(url, position: .end))
        XCTAssertEqual(state.song, sample, "nothing is read until the file queue runs")
        XCTAssertNil(state.openSongFile)
        XCTAssertEqual(state.program.plan.items, items)
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.song, hymn)
        XCTAssertEqual(state.openSongFile, url)
        XCTAssertEqual(state.program.plan.items.map(\.song), items.map(\.song) + [hymn.id])
    }

    func testServiceCommandsReturnBeforeTheFileIsReadAndApplyItAfterwards() throws {
        let (state, library) = try stateWithLibrary()
        try library.save(hymn)
        let plan = Plan(title: "Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, song: hymn.id)]), url = try library.save(plan)
        state.fileQueue.suspend()
        state.perform(.openService(url))
        XCTAssertTrue(state.isServiceLoading)
        XCTAssertNotEqual(state.program.plan, plan, "nothing is read until the file queue runs")
        state.fileQueue.resume()
        settle(state)
        XCTAssertFalse(state.isServiceLoading)
        XCTAssertEqual(state.program.plan, plan)
        XCTAssertEqual(state.program.slides.map(\.slide.lines), [["Invented line"]])
        XCTAssertEqual(state.serviceFile, url)
        XCTAssertFalse(state.hasUnsavedServiceChanges)
    }

    func testANewerRequestWinsOverAnOlderReadThatFinishesLater() throws {
        let (state, library) = try stateWithLibrary()
        let songURL = try library.save(hymn)
        let older = try library.save(Plan(title: "Older Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, title: "Lost Song", song: UUID())]))
        let newer = Plan(title: "Newer Invented", date: "2026-11-16", items: [PlanItem(id: "b", kind: .song, song: hymn.id)]), newerURL = try library.save(newer)
        state.fileQueue.suspend()
        state.perform(.openLibrarySong(songURL))
        state.perform(.loadSong(other))
        state.perform(.openService(older))
        state.perform(.openService(newerURL))
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.song, other, "a song opened from elsewhere after the request wins")
        XCTAssertNil(state.openSongFile)
        XCTAssertEqual(state.program.plan, newer)
        XCTAssertEqual(state.serviceFile, newerURL)
        XCTAssertNil(state.alert, "the older service's missing song is not reported")
        XCTAssertFalse(state.isServiceLoading)
    }

    func testAMissingFileStillReportsTheSameAlertAndChangesNothing() throws {
        let (state, library) = try stateWithLibrary()
        let missing = library.plansFolder.appendingPathComponent("missing.plan.json"), plan = state.program.plan, song = state.song
        let unreadableService = AppAlert(title: Strings.text("The service could not be opened."), message: Strings.text("This file is not a valid service file."))
        for command in [AppCommand.openService(missing), .newServiceFromTemplate(missing)] {
            state.perform(command)
            settle(state)
            XCTAssertEqual(state.alert, unreadableService)
            XCTAssertEqual(state.program.plan, plan)
            XCTAssertFalse(state.isServiceLoading)
        }
        state.perform(.openLibrarySong(library.songsFolder.appendingPathComponent("missing.song.json")))
        settle(state)
        XCTAssertEqual(state.alert, AppAlert(title: Strings.text("The song could not be opened."), message: Strings.text("This file could not be read.")))
        XCTAssertEqual(state.song, song)
        XCTAssertNil(state.openSongFile)
    }
}
