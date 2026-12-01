import AppKit
import GSSCore
import GSSLibrary
import os
import XCTest
@testable import GSSApp

extension XCTestCase {
    /// Waits until every file read `state` started has run on its file queue and its result has been applied on the main actor;
    /// a stuck queue fails the test after 10 seconds instead of hanging it. It takes more turns while library reads and saves wait for each other.
    @MainActor func settle(_ state: AppState, turns: Int = 2) {
        let read = expectation(description: "file reads run")
        state.fileQueue.async { read.fulfill() }
        wait(for: [read], timeout: 10)
        let applied = expectation(description: "file reads applied")
        DispatchQueue.main.async { applied.fulfill() }
        wait(for: [applied], timeout: 10)
        guard turns > 1 || state.isRunningFileStep else { return }
        guard turns > -10 else { return XCTFail("A library read or save is still running after the last turn; the chain of steps stalled.") }
        settle(state, turns: turns - 1)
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
        settle(state)
        return (state, try Library.open(folder))
    }

    /// Makes the library's Plans folder a file, so saving a service fails.
    private func breakPlans(_ library: Library) throws {
        try FileManager.default.removeItem(at: library.plansFolder)
        try Data().write(to: library.plansFolder)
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
        let missing = library.plansFolder.appendingPathComponent("missing.plan.json"), song = state.song
        let unreadableService = AppAlert(title: Strings.text("The service could not be opened."), message: Strings.text("This file is not a valid service file."))
        for command in [AppCommand.openService(missing), .newServiceFromTemplate(missing)] {
            let (fresh, _) = try stateWithLibrary(), plan = fresh.program.plan
            fresh.perform(command)
            settle(fresh)
            XCTAssertEqual(fresh.alert, unreadableService)
            XCTAssertEqual(fresh.program.plan, plan)
            XCTAssertFalse(fresh.isServiceLoading)
        }
        state.perform(.openLibrarySong(library.songsFolder.appendingPathComponent("missing.song.json")))
        settle(state)
        XCTAssertEqual(state.alert, AppAlert(title: Strings.text("The song could not be opened."), message: Strings.text("This file could not be read.")))
        XCTAssertEqual(state.song, song)
        XCTAssertNil(state.openSongFile)
    }

    /// S1b: putting something on air or clearing while a service loads drops the load, so it never takes the screens off later.
    func testGoingOnAirWhileAServiceLoadsKeepsWhatIsOnAir() throws {
        let (state, library) = try stateWithLibrary()
        try library.save(hymn)
        let url = try library.save(Plan(title: "Invented", date: "2026-11-15", items: [PlanItem(id: "a", kind: .song, song: hymn.id)])), plan = state.program.plan
        for command in [AppCommand.goToSlide(0), .clearSlide] {
            state.fileQueue.suspend()
            state.perform(.openService(url))
            state.perform(command)
            XCTAssertFalse(state.isServiceLoading)
            let shown = state.shownLines
            state.fileQueue.resume()
            settle(state)
            XCTAssertEqual(state.program.plan, plan, "\(command)")
            XCTAssertEqual(state.programIndex, 0, "\(command)")
            XCTAssertEqual(state.shownLines, shown, "\(command)")
            XCTAssertNil(state.serviceFile)
        }
        XCTAssertTrue(state.isCleared)
    }

    /// S1b: editing the plan while a service loads keeps the edit and drops the load; other commands, such as changing the mode, leave the load alone.
    func testEditingTheServiceWhileAnotherLoadsKeepsTheEdit() throws {
        let (state, library) = try stateWithLibrary()
        let other = Plan(title: "Other Invented", date: "2026-11-15", items: []), url = try library.save(other)
        state.fileQueue.suspend()
        state.perform(.openService(url))
        state.perform(.setServiceInfo(title: "Edited Invented", date: "2026-11-20"))
        XCTAssertFalse(state.isServiceLoading)
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.program.plan.title, "Edited Invented")
        XCTAssertTrue(state.hasUnsavedServiceChanges)
        XCTAssertNil(state.serviceFile)
        state.fileQueue.suspend()
        state.perform(.openService(url))
        state.perform(.setMode(.live))
        XCTAssertTrue(state.isServiceLoading)
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.program.plan, other)
        XCTAssertEqual(state.serviceFile, url)
    }

    /// S1b: a song added after the selected item goes after that item even when the plan changes before the file is read, or at the end once it is gone.
    func testAnAddGoesAfterTheItemSelectedWhenItWasAsked() throws {
        let (state, library) = try stateWithLibrary()
        let url = try library.save(hymn)
        state.perform(.openPlan(Plan(title: "Invented", items: ["a", "b", "c"].map { PlanItem(id: $0, kind: .item, title: $0) }), songs: []))
        state.perform(.openLibrarySong(url))
        settle(state)
        for (selected, expected) in [(1, ["b", "Invented Hymn", "c"]), (0, ["Invented Hymn", "c", "Invented Hymn"])] {
            state.perform(.selectPlanItem(selected))
            state.fileQueue.suspend()
            state.addOpenSongToService(atEnd: false)
            state.perform(.removePlanItem(at: 0))
            state.fileQueue.resume()
            settle(state)
            XCTAssertEqual(state.program.plan.items.map(\.title), expected)
        }
    }

    /// S1b: the launch sequence, and pausing a video or saving while a service loads, keep the load: they change nothing it would undo.
    func testLaunchCommandsAndSavingKeepAPendingLoad() throws {
        let (state, library) = try stateWithLibrary()
        let plan = Plan(title: "Launch Invented", date: "2026-11-15", items: []), url = try library.save(plan)
        state.fileQueue.suspend()
        for command in [AppCommand.openLaunchService, .openMostRecentSong, .setMode(.live), .toggleVideoPause, .seekVideo(by: 5)] {
            state.perform(command)
        }
        XCTAssertTrue(state.isServiceLoading)
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.program.plan, plan)
        XCTAssertEqual(state.serviceFile?.resolvingSymlinksInPath(), url.resolvingSymlinksInPath(), "the launch lists plans under the resolved temporary path")
        XCTAssertFalse(state.isServiceLoading)
        // Saving the current service while another one opens keeps the opening.
        let next = Plan(title: "Next Invented", date: "2026-11-16", items: []), nextURL = try library.save(next)
        state.fileQueue.suspend()
        state.perform(.openService(nextURL))
        state.perform(.saveService)
        XCTAssertTrue(state.isServiceLoading)
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.program.plan, next)
        XCTAssertEqual(state.serviceFile, nextURL)
    }

    /// S1b: every command that puts something on air or clears drops a pending load.
    func testEveryOnAirCommandDropsAPendingLoad() throws {
        let (state, library) = try stateWithLibrary()
        let url = try library.save(Plan(title: "Other Invented", date: "2026-11-15", items: [])), plan = state.program.plan
        for command in [AppCommand.goToSlide(0), .nextSlide, .previousSlide, .clearSlide, .clearAll] {
            state.fileQueue.suspend()
            state.perform(.openService(url))
            state.perform(command)
            XCTAssertFalse(state.isServiceLoading, "\(command)")
            state.fileQueue.resume()
            settle(state)
            XCTAssertEqual(state.program.plan, plan, "\(command)")
            XCTAssertNil(state.serviceFile, "\(command)")
        }
    }

    /// S1c: saving returns before the write; the service and the song are marked saved once written, and only while unchanged since.
    func testSavingReturnsBeforeTheWriteAndMarksItSavedAfter() throws {
        let (state, library) = try stateWithLibrary()
        state.perform(.setServiceInfo(title: "Saved Invented", date: "2026-11-21"))
        state.fileQueue.suspend()
        state.perform(.saveService)
        state.perform(.saveSong)
        XCTAssertTrue(state.hasUnsavedServiceChanges, "nothing is saved until the file queue runs")
        XCTAssertNil(state.serviceFile)
        XCTAssertNil(state.openSongFile)
        state.fileQueue.resume()
        settle(state)
        XCTAssertFalse(state.hasUnsavedServiceChanges)
        let plans = try library.plans().plans
        XCTAssertEqual(plans.map(\.plan), [state.program.plan])
        XCTAssertEqual(state.serviceFile?.resolvingSymlinksInPath(), plans.first?.url.resolvingSymlinksInPath())
        XCTAssertEqual(try library.songs().songs.map { $0.url.resolvingSymlinksInPath() }, [try XCTUnwrap(state.openSongFile).resolvingSymlinksInPath()])
        let taken = expectation(description: "the saves took what to write"), gate = DispatchSemaphore(value: 0)
        state.perform(.saveService)
        state.fileQueue.async { DispatchQueue.main.async { taken.fulfill() }; gate.wait() }
        wait(for: [taken], timeout: 10)
        state.perform(.setServiceInfo(title: "Edited Invented", date: "2026-11-21"))
        gate.signal()
        settle(state)
        XCTAssertTrue(state.hasUnsavedServiceChanges, "an edit made while the save was written stays unsaved")
        state.perform(.setLines(sectionID: state.song.sections[0].id, lines: ["Edited invented line"]))
        let (song, plan, file) = (state.song, state.program.plan, state.serviceFile)
        state.fileQueue.suspend()
        state.perform(.saveService)
        state.perform(.saveSong)
        state.perform(.loadSong(other))
        state.perform(.openPlan(Plan(title: "Other Invented", items: []), songs: []))
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(try library.songs().songs.map(\.song), [song], "the song asked for is written with its edits, not the one loaded later")
        XCTAssertNil(state.openSongFile)
        XCTAssertEqual(try library.plans().plans.map(\.plan), [plan], "the plan asked for is written, not the one opened later")
        XCTAssertEqual(state.serviceFile, file, "the plan opened later keeps its own state")
    }

    /// S1c: a failed save keeps the unsaved changes and shows the same alert as before; asked before the service is replaced, it refuses that.
    func testAFailedSaveKeepsTheChangesAndRefusesTheReplacement() throws {
        let (state, library) = try stateWithLibrary(), controller = MainWindowController(state: state)
        // Visible, so the controller shows the save's alert as a sheet instead of a modal alert that would wait for a click.
        controller.window?.orderFront(nil)
        try XCTSkipUnless(controller.window?.isVisible == true, "the alert would wait for a click")
        addTeardownBlock { controller.window?.attachedSheet.map { controller.window?.endSheet($0) }; controller.close() }
        try breakPlans(library)
        state.perform(.setServiceInfo(title: "Edited Invented", date: "2026-11-21"))
        state.perform(.saveService)
        settle(state)
        XCTAssertTrue(state.hasUnsavedServiceChanges)
        XCTAssertNil(state.serviceFile)
        XCTAssertEqual(state.alert?.title, Strings.text("The service could not be saved."))
        let plan = state.program.plan
        var asked = 0
        XCTAssertFalse(controller.mayReplaceService { _ in asked += 1; return .alertFirstButtonReturn }, "Save failed, so nothing replaces the service")
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(state.hasUnsavedServiceChanges)
        XCTAssertEqual(state.program.plan, plan)
        try FileManager.default.removeItem(at: library.plansFolder)
        XCTAssertTrue(controller.mayReplaceService { _ in .alertFirstButtonReturn })
        XCTAssertFalse(state.hasUnsavedServiceChanges, "a save that worked is applied before the service is replaced")
        XCTAssertEqual(try library.plans().plans.map(\.plan), [plan])
    }

    /// S1c: a save asked for while the library folder opens goes to the new folder.
    func testASaveAskedForWhileTheLibraryFolderOpensGoesToTheNewFolder() throws {
        let (state, old) = try stateWithLibrary()
        let new = FileManager.default.temporaryDirectory.appendingPathComponent("FileReadTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: new) }
        state.fileQueue.suspend()
        state.perform(.chooseLibraryFolder(new))
        state.perform(.saveSong)
        state.perform(.saveService)
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.libraryFolder, new)
        XCTAssertEqual(try old.songs().songs.count, 0)
        XCTAssertEqual(try old.plans().plans.count, 0)
        XCTAssertEqual(try Library.open(new).songs().songs.map(\.song.id), [state.song.id])
        XCTAssertEqual(try Library.open(new).plans().plans.map(\.plan.id), [state.program.plan.id])
    }

    /// S1b, S1c: an add asked for before a service request that is then dropped stays in the current service.
    func testAnAddIsKeptWhenTheServiceAskedForAfterItIsDropped() throws {
        let (state, library) = try stateWithLibrary()
        let song = try library.save(hymn), url = try library.save(Plan(title: "Other Invented", date: "2026-11-15", items: []))
        let id = state.program.plan.id
        state.fileQueue.suspend()
        state.perform(.addToService(song, position: .end))
        state.perform(.openService(url))
        state.perform(.goToSlide(0))
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.program.plan.id, id)
        XCTAssertEqual(state.program.plan.items.last?.song, hymn.id)
        XCTAssertTrue(state.hasUnsavedServiceChanges)
    }

    /// S1c: a save asked for while an add is still read writes the plan with the add.
    func testAServiceSavedWhileAnAddIsReadIsWrittenWithIt() throws {
        let (state, library) = try stateWithLibrary()
        let song = try library.save(hymn)
        state.fileQueue.suspend()
        state.perform(.addToService(song, position: .end))
        state.perform(.saveService)
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.program.plan.items.last?.song, hymn.id)
        XCTAssertEqual(try library.plans().plans.map(\.plan), [state.program.plan])
        XCTAssertFalse(state.hasUnsavedServiceChanges)
    }

    /// S1c: media imported while the library folder opens goes to the new folder.
    func testMediaImportedWhileTheLibraryFolderOpensGoesToTheNewFolder() throws {
        let (state, old) = try stateWithLibrary()
        let new = FileManager.default.temporaryDirectory.appendingPathComponent("FileReadTests-\(UUID().uuidString)")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Invented-\(UUID().uuidString).png")
        addTeardownBlock { try? FileManager.default.removeItem(at: new); try? FileManager.default.removeItem(at: file) }
        try Data([1, 2, 3]).write(to: file)
        state.fileQueue.suspend()
        state.perform(.chooseLibraryFolder(new))
        state.perform(.importMedia([file]))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        state.fileQueue.resume()
        settle(state)
        let imported = expectation(description: "media imported")
        withExtendedLifetime(state.$isImportingMedia.first { !$0 }.sink { _ in imported.fulfill() }) { wait(for: [imported], timeout: 10) }
        XCTAssertEqual(try old.media().count, 0)
        XCTAssertEqual(try Library.open(new).media().count, 1)
    }

    /// S1c (M-A): reopening the song being saved shows what was saved.
    func testReopeningTheSongBeingSavedShowsTheSavedEdits() throws {
        let (state, library) = try stateWithLibrary()
        let url = try library.save(hymn)
        state.perform(.openLibrarySong(url)); settle(state)
        state.perform(.setLines(sectionID: state.song.sections[0].id, lines: ["Edited invented line"]))
        let edited = state.song
        state.fileQueue.suspend()
        state.perform(.saveSong)
        state.perform(.openLibrarySong(url))
        state.fileQueue.resume()
        settle(state, turns: 3)
        XCTAssertEqual(try library.songs().songs.map(\.song), [edited])
        XCTAssertEqual(state.song, edited, "the song reopened is the one just saved")
    }

    /// S1c (M-A): reopening the service being saved shows what was saved.
    func testReopeningTheServiceBeingSavedShowsTheSavedEdits() throws {
        let (state, library) = try stateWithLibrary()
        let url = try library.save(Plan(title: "Invented", date: "2026-11-15", items: []))
        state.perform(.openService(url)); settle(state)
        state.perform(.setServiceInfo(title: "Edited Invented", date: "2026-11-15"))
        let edited = state.program.plan
        state.fileQueue.suspend()
        state.perform(.saveService)
        state.perform(.openService(url))
        state.fileQueue.resume()
        settle(state, turns: 3)
        XCTAssertEqual(try library.plans().plans.map(\.plan), [edited])
        XCTAssertEqual(state.program.plan, edited, "the service reopened is the one just saved")
        XCTAssertFalse(state.hasUnsavedServiceChanges)
    }

    /// S1c: a write that failed before quitting does not keep the app open.
    func testAWriteThatFailedBeforeQuittingDoesNotCancelIt() throws {
        let (state, library) = try stateWithLibrary()
        try breakPlans(library)
        state.perform(.saveService); settle(state)
        XCTAssertEqual(state.alert?.title, Strings.text("The service could not be saved."))
        var finished: [Bool] = []
        state.finishWrites { finished.append($0) }
        settle(state)
        XCTAssertEqual(finished, [true])
    }

    /// S1c: quitting also waits for a job that an earlier job's result queues on the file queue, outside the library steps.
    func testQuittingWaitsForAJobQueuedByAResult() throws {
        let (state, _) = try stateWithLibrary()
        let queue = state.fileQueue, ran = OSAllocatedUnfairLock(initialState: false)
        queue.async { DispatchQueue.main.async { queue.async { usleep(200_000); ran.withLock { $0 = true } } } }
        var finished: [Bool] = []
        state.finishWrites { _ in finished.append(ran.withLock { $0 }) }
        settle(state)
        XCTAssertEqual(finished, [true])
    }

    /// S1c: quitting waits for the writes asked for before it, and only a failed write keeps the app open.
    func testQuittingWaitsForPendingWritesAndOnlyAFailedWriteCancelsIt() throws {
        let (state, library) = try stateWithLibrary()
        var finished: [Bool] = []
        state.fileQueue.suspend()
        state.perform(.saveService)
        state.perform(.openLibrarySong(library.songsFolder.appendingPathComponent("missing.song.json")))
        state.finishWrites { finished.append($0) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(finished, [], "quitting waits while the save is pending")
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(finished, [true], "a song that could not be opened does not keep the app open")
        XCTAssertEqual(state.alert?.title, Strings.text("The song could not be opened."))
        XCTAssertEqual(try library.plans().plans.count, 1)
        try breakPlans(library)
        state.perform(.saveService)
        state.finishWrites { finished.append($0) }
        settle(state)
        XCTAssertEqual(finished, [true, false])
    }

    /// S1b: a service load waiting behind a save is dropped by going on air.
    func testAServiceLoadWaitingBehindASaveIsDroppedByGoingOnAir() throws {
        let (state, library) = try stateWithLibrary()
        let url = try library.save(Plan(title: "Invented", date: "2026-11-15", items: []))
        state.fileQueue.suspend()
        state.perform(.saveSong)
        state.perform(.openService(url))
        XCTAssertTrue(state.isServiceLoading)
        state.perform(.goToSlide(0))
        XCTAssertFalse(state.isServiceLoading)
        state.fileQueue.resume()
        settle(state, turns: 3)
        XCTAssertEqual(state.program.plan.title, "Sample")
        XCTAssertFalse(state.isRunningFileStep)
    }

    /// S1c: quitting waits for a save still waiting in the chain, and its failure cancels quitting.
    func testQuittingWaitsForAChainedSaveAndItsFailureCancelsIt() throws {
        let (state, library) = try stateWithLibrary()
        let song = try library.save(hymn)
        try breakPlans(library)
        state.fileQueue.suspend()
        state.perform(.openLibrarySong(song))
        state.perform(.saveService)
        var finished: [Bool] = []
        state.finishWrites { finished.append($0) }
        state.fileQueue.resume()
        settle(state, turns: 4)
        XCTAssertEqual(finished, [false])
    }

    /// S1c: a failed read in the chain neither stalls later reads nor cancels quitting.
    func testAFailedReadDoesNotStallTheChainOrCancelQuitting() throws {
        let (state, library) = try stateWithLibrary()
        let url = try library.save(hymn)
        state.perform(.openLibrarySong(library.songsFolder.appendingPathComponent("missing.song.json")))
        state.perform(.openLibrarySong(url))
        var finished: [Bool] = []
        state.finishWrites { finished.append($0) }
        settle(state, turns: 4)
        XCTAssertEqual(state.song, hymn)
        XCTAssertEqual(finished, [true])
    }

    /// S1f: reads asked for right after choosing another library folder read the new folder, and resolve without the old folder's index.
    func testReadsAskedForWhileTheLibraryFolderOpensReadTheNewFolder() throws {
        let (oldFolder, newFolder, indexes) = (temporaryFolder(), temporaryFolder(), temporaryFolder())
        let old = try Library.open(oldFolder), new = try Library.open(newFolder)
        let oldHymn = Song(id: hymn.id, title: hymn.title, language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Old invented line"])])])
        try old.save(oldHymn)
        try old.save(Plan(title: "Old Invented", date: "2026-11-15", items: []))
        try new.save(hymn)
        let plan = Plan(title: "New Invented", date: "2026-11-16", items: [PlanItem(id: "a", kind: .song, song: hymn.id)])
        try new.save(plan)
        try FileManager.default.createDirectory(at: indexes, withIntermediateDirectories: true)
        let state = AppState(indexURL: { indexes.appendingPathComponent("\($0.id.uuidString).sqlite") })
        state.perform(.chooseLibraryFolder(oldFolder))
        settle(state)
        let indexed = expectation(description: "the old folder's index is open")
        withExtendedLifetime(state.$isLibraryLoading.first { !$0 }.sink { _ in indexed.fulfill() }) { wait(for: [indexed], timeout: 10) }
        state.fileQueue.suspend()
        state.perform(.chooseLibraryFolder(newFolder))
        state.perform(.openLaunchService)
        state.perform(.openMostRecentSong)
        state.fileQueue.resume()
        settle(state, turns: 3)
        XCTAssertEqual(state.libraryFolder, newFolder)
        XCTAssertEqual(state.program.plan, plan)
        XCTAssertEqual(state.program.slides.map(\.slide.lines), [["Invented line"]], "the plan is resolved in the new folder, not through the old index")
        XCTAssertEqual(state.song, hymn)
        XCTAssertNil(state.alert)
    }

    /// S1g: presentations are listed on the file queue and applied on the main actor; nothing is read on the main thread.
    func testPresentationsAreListedOnTheFileQueue() throws {
        _ = TestHome.folder
        let index = DispatchQueue(label: "FileReadTests index"), state = AppState(settings: nil, indexQueue: index), folder = temporaryFolder()
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let text = PresentationElement(id: "t", kind: .text, slot: "lyrics", text: ["en": "Invented title"])
        let deck = Presentation(title: "Invented Deck", slides: [PresentationSlide(id: "s1", elements: [text])])
        try Library.open(folder).save(deck)
        state.fileQueue.suspend()
        state.perform(.openLibraryIndex)
        index.sync {}
        mainTurn()
        XCTAssertEqual(state.libraryPresentations, [], "nothing is listed until the file queue runs")
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.libraryPresentations.map(\.presentation), [deck])
    }

    /// S1g: a service menu shows the plans already listed at once, without reading the files on the main thread, and fills in when the list arrives and after a save.
    func testTheServiceMenusShowTheListedPlansAndFillInAfterASave() throws {
        let (state, library) = try stateWithLibrary()
        try library.save(Plan(title: "Invented Template", items: []))
        state.perform(.openLibraryIndex)
        settle(state)
        let menus = ServiceMenus(state: state)
        try library.save(Plan(title: "Invented Service", date: "2026-11-15", items: []))
        let entry = { (title: String, date: String) in String(format: Strings.text("%1$@ — %2$@"), title, ServiceDate.display(date) ?? "") }
        state.fileQueue.suspend()
        menus.menuNeedsUpdate(menus.templates)
        menus.menuNeedsUpdate(menus.recent)
        XCTAssertEqual(menus.templates.items.map(\.title), ["Invented Template"], "the list in memory, at once")
        XCTAssertEqual(menus.recent.items.map(\.title), [Strings.text("None")], "nothing is read on the main thread")
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(menus.recent.items.map(\.title), [entry("Invented Service", "2026-11-15")], "an open menu fills in when the list arrives")
        state.perform(.setServiceInfo(title: "Saved Invented", date: "2026-11-16"))
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertEqual(menus.recent.items.map(\.title), [entry("Saved Invented", "2026-11-16"), entry("Invented Service", "2026-11-15")])
        XCTAssertEqual(menus.templates.items.map(\.title), ["Invented Template"])
    }

    /// S1g: opening a service menu shows the list it has, then fills in with the plans on disk now.
    func testOpeningAServiceMenuFillsInWithThePlansOnDiskNow() throws {
        let (state, library) = try stateWithLibrary()
        try library.save(Plan(title: "Invented Service", date: "2026-11-15", items: []))
        state.perform(.openLibraryIndex)
        settle(state)
        let menus = ServiceMenus(state: state)
        for file in try FileManager.default.contentsOfDirectory(at: library.plansFolder, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: file) }
        try library.save(Plan(title: "Invented Template Added", items: []))
        menus.menuNeedsUpdate(menus.recent)
        menus.menuNeedsUpdate(menus.templates)
        settle(state)
        XCTAssertEqual(menus.recent.items.map(\.title), [Strings.text("None")], "a service deleted by another app leaves the menu")
        XCTAssertEqual(menus.templates.items.map(\.title), ["Invented Template Added"], "a template added by another app appears")
    }

    /// S1g: a list that cannot be read keeps the last good one, and the menus never offer the plans of the library chosen before.
    func testTheServiceMenusKeepTheLastGoodListAndNeverShowAnotherLibrary() throws {
        let (state, library) = try stateWithLibrary(), new = try Library.open(temporaryFolder())
        try library.save(Plan(title: "Invented Template", items: []))
        try new.save(Plan(title: "New Invented Template", items: []))
        state.perform(.openLibraryIndex)
        settle(state)
        let menus = ServiceMenus(state: state), manifest = library.folder.appendingPathComponent("library.json"), saved = try Data(contentsOf: manifest)
        try Data("not a library".utf8).write(to: manifest)
        menus.menuNeedsUpdate(menus.templates)
        settle(state)
        XCTAssertEqual(menus.templates.items.map(\.title), ["Invented Template"], "a failed read keeps the last good list")
        try saved.write(to: manifest)
        let paused = state.$libraryFolder.dropFirst().sink { _ in state.fileQueue.suspend() }
        state.perform(.chooseLibraryFolder(new.folder))
        settle(state, turns: 1)
        paused.cancel()
        XCTAssertEqual(menus.templates.items.map(\.title), [Strings.text("None")], "the plans of the library chosen before leave once another is chosen")
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(menus.templates.items.map(\.title), ["New Invented Template"])
    }

    /// S1g: media is listed on the media queue, from the folder chosen last; a list of the folder before is dropped.
    func testTheMediaListFollowsTheFolderChosenLast() throws {
        let (state, old) = try stateWithLibrary(), new = temporaryFolder()
        settleMedia(state)
        for (library, name) in [(old, "Old.mov"), (try Library.open(new), "New.mov")] {
            let media = library.folder.appendingPathComponent("Media")
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            try Data([0, 0, 0, 1]).write(to: media.appendingPathComponent(name))
        }
        state.mediaQueue.suspend()
        state.perform(.loadMedia)
        mainTurn()
        XCTAssertEqual(state.mediaFiles, [], "nothing is listed until the media queue runs")
        state.mediaQueue.resume()
        settleMedia(state)
        XCTAssertEqual(state.mediaFiles.map(\.path), ["Media/Old.mov"])
        state.fileQueue.suspend()
        state.perform(.chooseLibraryFolder(new))
        state.perform(.loadMedia)
        state.fileQueue.resume()
        settle(state)
        settleMedia(state)
        XCTAssertEqual(state.mediaFiles.map(\.path), ["Media/New.mov"])
    }

    /// S1g: File > Open Song reads and imports the file on the file queue, and a file that cannot be opened shows the same alert as before.
    func testOpenSongReadsTheFileOnTheFileQueueAndReportsTheSameAlert() throws {
        let (state, _) = try stateWithLibrary(), folder = temporaryFolder(), sample = state.song
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Invented Morning.txt"), empty = folder.appendingPathComponent("Empty.txt")
        try Data("Invented first line\nInvented second line".utf8).write(to: file)
        try Data().write(to: empty)
        state.fileQueue.suspend()
        state.perform(.openSongFile(file))
        XCTAssertEqual(state.song, sample, "nothing is read until the file queue runs")
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.song.title, "Invented Morning")
        XCTAssertEqual(state.slides.flatMap(\.lines), ["Invented first line", "Invented second line"])
        XCTAssertNil(state.alert)
        let opened = state.song
        for (url, reason) in [(folder.appendingPathComponent("Missing.txt"), "This file could not be read."), (empty, "This file has no lyrics.")] {
            state.perform(.openSongFile(url))
            settle(state)
            XCTAssertEqual(state.alert, AppAlert(title: Strings.text("The song could not be opened."), message: Strings.text(reason)))
            XCTAssertEqual(state.song, opened)
        }
    }

    /// S1g: File > Open Song still reports the verses left out, and a newer song request drops an Open Song still being read.
    func testOpenSongReportsSkippedVersesAndANewerSongRequestDropsIt() throws {
        let (state, _) = try stateWithLibrary(), folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let xml = folder.appendingPathComponent("Field.xml"), text = folder.appendingPathComponent("Invented Evening.txt")
        try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <song xmlns="http://openlyrics.info/namespace/2009/song" version="0.9">
              <properties><titles><title>Invented Field</title></titles></properties>
              <lyrics>
                <verse name="v1" lang="en"><lines>Invented light<br/>Invented wind</lines></verse>
                <verse name="v1" lang="es"><lines>Una sola línea inventada</lines></verse>
              </lyrics>
            </song>
            """.utf8).write(to: xml)
        try Data("Invented evening line".utf8).write(to: text)
        state.perform(.openSongFile(xml))
        settle(state)
        XCTAssertEqual(state.song.title, "Invented Field")
        XCTAssertEqual(state.alert, SongFile.skippedAlert([OpenLyricsImporter.SkippedVerse(name: "v1", language: "es", reason: .lineCountMismatch)]))
        state.fileQueue.suspend()
        state.perform(.openSongFile(text))
        state.perform(.loadSong(hymn))
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.song, hymn, "the song asked for last wins")
    }

    /// Waits for one turn of the main queue.
    private func mainTurn() {
        let turn = expectation(description: "main turn")
        DispatchQueue.main.async { turn.fulfill() }
        wait(for: [turn], timeout: 10)
    }

    /// Waits until the media lists asked for so far have run on the media queue and been applied on the main actor.
    private func settleMedia(_ state: AppState) {
        let listed = expectation(description: "media listed")
        state.mediaQueue.async { DispatchQueue.main.async { listed.fulfill() } }
        wait(for: [listed], timeout: 10)
    }

    /// A folder in the temporary directory, removed after the test.
    private func temporaryFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FileReadTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
