import GSSCore
import GSSLibrary
import os
import XCTest
@testable import GSSApp

/// ADR 0013, section 2 (issue #184): the items in conflict are listed from the conflict copies on disk, and each resolution leaves exactly the
/// expected files, the discarded version in the Trash, here a test folder. Every text here is invented.
@MainActor final class ConflictResolutionTests: XCTestCase {
    private var trash, discarded: URL!
    private let hymn = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])

    /// A state with a new library and its own journal whose service, with one song, is in conflict: its file changed to "Disk" outside the app,
    /// or removed, then the service saved as "My Edit". The Trash fails `trashFailures` times, then `afterTrash` runs after each file it takes;
    /// a Trash that always fails has the folder `discarded` to fall back on. `editedWhileSaving` retitles the service after the save is asked for.
    private func serviceInConflict(removed: Bool = false, trashFailures: Int = 0, editedWhileSaving: String? = nil,
                                   afterTrash: @escaping @Sendable (URL) -> Void = { _ in }) throws -> (AppState, URL, Diagnostics) {
        _ = TestHome.folder
        let journal = FileManager.default.temporaryDirectory.appendingPathComponent("ConflictResolutionTests-\(UUID().uuidString)")
        let folder = journal.appendingPathExtension("library"), trash = journal.appendingPathExtension("trash"), discarded = journal.appendingPathExtension("discarded")
        addTeardownBlock { for url in [journal, folder, trash, discarded] { try? FileManager.default.removeItem(at: url) } }
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        (self.trash, self.discarded) = (trash, discarded)
        let diagnostics = Diagnostics(folder: journal), failures = OSAllocatedUnfairLock(initialState: trashFailures)
        let state = AppState(settings: nil, diagnostics: diagnostics, trash: { url in
            if failures.withLock({ $0 -= 1; return $0 >= 0 }) { throw CocoaError(.featureUnsupported) }
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString + url.lastPathComponent)) // names never clash, as in the Trash
            afterTrash(url)
        }, discarded: trashFailures == .max ? discarded : nil)
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let library = try Library.open(folder), items = [PlanItem(id: "p1", kind: .song, song: hymn.id)]
        try library.save(hymn)
        let url = try library.save(Plan(title: "Invented", date: "2026-11-15", items: items))
        state.perform(.openService(url))
        settle(state)
        if removed { try FileManager.default.removeItem(at: url) } else { try Plan(id: state.program.plan.id, title: "Disk", date: "2026-11-15", items: items).encoded().write(to: url) }
        state.perform(.setServiceInfo(title: "My Edit", date: "2026-11-15"))
        state.perform(.saveService)
        if let editedWhileSaving {
            // Once the save's write is queued with the plan as it was, before its conflict is applied.
            state.fileQueue.sync {}
            let started = expectation(description: "the save's write is queued")
            DispatchQueue.main.async { started.fulfill() }
            wait(for: [started], timeout: 10)
            state.perform(.setServiceInfo(title: editedWhileSaving, date: "2026-11-15"))
        }
        settle(state, turns: 3)
        return (state, url, diagnostics)
    }

    /// The plan titles in a folder, by file name.
    private func titles(in folder: URL) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .map { ($0.lastPathComponent, try Plan.decode(from: Data(contentsOf: $0)).title) })
    }

    private func resolve(_ state: AppState, _ choice: ConflictChoice) {
        state.perform(.resolveConflict(state.program.plan.id, choice))
        settle(state, turns: 4)
    }

    private func journal(_ diagnostics: Diagnostics) throws -> String {
        let journal = try XCTUnwrap(diagnostics.journal)
        journal.queue.sync {}
        return try String(contentsOf: journal.folder.appendingPathComponent("journal.jsonl"), encoding: .utf8)
    }

    /// Checks the resolution's journal event, without a title or path, and that a later save of the service writes over its file.
    private func checkResolved(_ state: AppState, _ url: URL, _ diagnostics: Diagnostics, as name: String) throws {
        XCTAssertEqual(state.conflicts, [:])
        let events = try journal(diagnostics)
        XCTAssertTrue(events.contains(#""activity":"\#(name)","kind":"service","name":"conflictResolved""#), events)
        XCTAssertFalse(events.contains("My Edit") || events.contains("conflict "), "no title or path")
        state.perform(.setServiceInfo(title: "Later", date: "2026-11-15"))
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent())[url.lastPathComponent], "Later")
        XCTAssertEqual(state.conflicts, [:], "no new conflict copy")
    }

    func testAConflictIsListedOnceSavedAndAfterARelaunch() throws {
        let (state, url, _) = try serviceInConflict()
        let conflict = try XCTUnwrap(state.conflicts[state.program.plan.id])
        XCTAssertEqual(conflict.file.lastPathComponent, url.lastPathComponent)
        XCTAssertEqual(try Plan.decode(from: Data(contentsOf: conflict.copy)).title, "My Edit")
        let library = try Library.open(state.libraryFolder), check = SaveCheck(), song = Song(title: "Second Hymn", language: "en", sections: hymn.sections)
        try Song(id: song.id, title: "Disk", language: "en", sections: song.sections).encoded().write(to: try library.save(song, checking: check))
        XCTAssertThrowsError(try library.save(song, checking: check))
        try FileManager.default.removeItem(at: library.presentationsFolder)
        XCTAssertEqual(library.conflicts().count, 2, "a missing folder is skipped")
        let relaunched = AppState(settings: nil)
        relaunched.perform(.chooseLibraryFolder(state.libraryFolder))
        settle(relaunched, turns: 3)
        XCTAssertEqual(relaunched.conflicts[conflict.id], conflict)
        XCTAssertEqual(relaunched.conflicts[song.id]?.kind, "song")
        XCTAssertEqual(relaunched.conflicts.count, 2)
    }

    func testKeepVersionOnDiskTrashesTheCopyAndReopensTheService() throws {
        let (state, url, diagnostics) = try serviceInConflict()
        resolve(state, .keepDisk)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent()), [url.lastPathComponent: "Disk"])
        XCTAssertEqual(Array(try titles(in: trash).values), ["My Edit"])
        XCTAssertEqual(state.program.plan.title, "Disk")
        try checkResolved(state, url, diagnostics, as: "keepDisk")
    }

    func testKeepMyVersionTrashesTheFileOnDiskAndTheCopy() throws {
        let (state, url, diagnostics) = try serviceInConflict()
        resolve(state, .keepMine)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent()), [url.lastPathComponent: "My Edit"])
        XCTAssertEqual(Set(try titles(in: trash).values), ["Disk", "My Edit"])
        XCTAssertEqual(state.program.plan.title, "My Edit")
        try checkResolved(state, url, diagnostics, as: "keepMine")
    }

    func testKeepBothMakesTheCopyASeparateServiceWithANewID() throws {
        let (state, url, diagnostics) = try serviceInConflict()
        resolve(state, .keepBoth)
        let plans = try Library.open(state.libraryFolder).plans().plans
        XCTAssertEqual(Set(plans.map(\.plan.title)), ["Disk", String(format: Strings.text("%@ (copy)"), "My Edit")])
        XCTAssertEqual(Set(plans.map(\.plan.id)).count, 2)
        XCTAssertEqual(plans.first { $0.plan.title == "Disk" }?.url.lastPathComponent, url.lastPathComponent)
        XCTAssertEqual(Array(try titles(in: trash).values), ["My Edit"])
        XCTAssertEqual(state.program.plan.title, "Disk", "the service is reopened from its file")
        try checkResolved(state, url, diagnostics, as: "keepBoth")
    }

    func testKeepVersionOnDiskReopensThePreparedSong() throws {
        let (state, _, _) = try serviceInConflict()
        let song = hymn
        let url = try Library.open(state.libraryFolder).save(song)
        state.perform(.openLibrarySong(url))
        settle(state)
        try Song(id: song.id, title: "Disk Hymn", language: "en", sections: song.sections).encoded().write(to: url)
        state.perform(.saveSong)
        settle(state, turns: 3)
        XCTAssertEqual(state.conflicts[song.id]?.kind, "song")
        state.perform(.resolveConflict(song.id, .keepDisk))
        settle(state, turns: 4)
        XCTAssertEqual(state.song.title, "Disk Hymn")
        XCTAssertEqual(state.program.songs[song.id]?.title, "Disk Hymn", "the service shows the version kept")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path), [url.lastPathComponent])
        XCTAssertNil(state.conflicts[song.id])
    }

    func testRestoreMyVersionWritesItWhereTheRemovedFileWas() throws {
        let (state, url, diagnostics) = try serviceInConflict(removed: true)
        resolve(state, .keepMine)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent()), [url.lastPathComponent: "My Edit"])
        XCTAssertEqual(Array(try titles(in: trash).values), ["My Edit"])
        try checkResolved(state, url, diagnostics, as: "restoreMine")
    }

    func testDiscardMyVersionTrashesTheCopy() throws {
        let (state, url, diagnostics) = try serviceInConflict(removed: true)
        resolve(state, .keepDisk)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent()), [:])
        XCTAssertEqual(Array(try titles(in: trash).values), ["My Edit"])
        XCTAssertEqual(state.conflicts, [:])
        XCTAssertTrue(try journal(diagnostics).contains(#""activity":"discardMine","kind":"service","name":"conflictResolved""#))
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertEqual(Array(try titles(in: url.deletingLastPathComponent()).values), [Strings.text("Service")], "a new service, saved without a copy")
    }

    func testKeepBothWithTheFileGoneIsJournaledAsKeepBoth() throws {
        let (state, _, diagnostics) = try serviceInConflict(removed: true)
        resolve(state, .keepBoth)
        XCTAssertTrue(try journal(diagnostics).contains(#""activity":"keepBoth","kind":"service","name":"conflictResolved""#))
    }

    func testEveryCopyOfAnItemGoesToTheTrash() throws {
        let (state, url, _) = try serviceInConflict()
        let older = url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().deletingPathExtension().lastPathComponent + " (conflict 2099-01-01 000000).plan.json")
        try Plan(id: state.program.plan.id, title: "Older", date: "2026-11-15", items: []).encoded().write(to: older)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: older.path)
        state.perform(.openLibraryIndex)
        settle(state)
        resolve(state, .keepMine)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent()), [url.lastPathComponent: "My Edit"], "the newest copy by date is kept")
        XCTAssertEqual(Set(try titles(in: trash).values), ["Disk", "My Edit", "Older"])
    }

    /// The files of a folder with their bytes, by name.
    private func contents(of folder: URL) throws -> [String: Data] {
        Dictionary(uniqueKeysWithValues: try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    /// The conflict view replaces the editor of an item in conflict, and the state refuses every edit and save of it: no new copy, nothing changes.
    func testAnItemInConflictCannotBeEditedOrSaved() throws {
        let (state, url, _) = try serviceInConflict()
        let songURL = try Library.open(state.libraryFolder).save(hymn)
        state.perform(.openLibrarySong(songURL))
        settle(state)
        try Song(id: hymn.id, title: "Disk Hymn", language: "en", sections: hymn.sections).encoded().write(to: songURL)
        state.perform(.saveSong)
        settle(state, turns: 3)
        XCTAssertNotNil(state.conflicts[hymn.id])
        let (plan, song) = (state.program.plan, state.song), folders = [url.deletingLastPathComponent(), songURL.deletingLastPathComponent()], files = try folders.map(contents)
        for command: AppCommand in [.setLines(sectionID: "v1", lines: ["Blocked"]), .addSection(kind: .chorus, at: 1), .insertArrangementItem(sectionID: "v1", at: 1)] { state.perform(command) }
        XCTAssertEqual(state.song, song, "song edits are refused")
        for command: AppCommand in [.setServiceInfo(title: "Blocked", date: "2026-11-15"), .insertPlanItem(PlanItem(id: "p2", kind: .header, title: "Blocked"), at: 1),
                                    .removePlanItem(at: 0), .updatePlanItem(at: 0, PlanItem(id: "p1", kind: .song, title: "Blocked", song: hymn.id))] { state.perform(command) }
        XCTAssertEqual(state.program.plan, plan, "service edits are refused")
        state.perform(.addToService(songURL, position: .end))
        settle(state)
        XCTAssertEqual(state.program.plan, plan, "adds to the service are refused")
        XCTAssertEqual(state.alert?.title, Strings.text("Resolve the conflict in Prepare before you change this item."), "and the operator is told")
        state.perform(.setMode(.live))
        state.perform(.saveService)
        XCTAssertEqual(state.alert?.title, Strings.text("Saving is paused until you resolve the conflict in Prepare."), "a refused Save tells the operator, in Live too")
        let songCopy = try XCTUnwrap(state.conflicts[hymn.id]).copy.lastPathComponent
        state.perform(.saveSong)
        XCTAssertEqual(state.alert?.message.contains(songCopy), true, "and names the copy of the song")
        state.saveService(waiting: true)
        settle(state, turns: 3)
        XCTAssertFalse(state.hasUnsavedServiceChanges)
        XCTAssertEqual(try folders.map(contents), files, "no new copy, nothing changed")
    }

    /// An edit made after a save is asked for and before its conflict is found goes into the copy too, so Keep My Version keeps it.
    func testAnEditMadeWhileTheConflictingSaveRunsIsKept() throws {
        let (state, url, diagnostics) = try serviceInConflict(editedWhileSaving: "Later Edit")
        XCTAssertEqual(Set(try titles(in: url.deletingLastPathComponent()).values), ["Disk", "Later Edit"], "the copy holds the later edit")
        XCTAssertFalse(state.hasUnsavedServiceChanges)
        XCTAssertEqual(try journal(diagnostics).components(separatedBy: "saveConflict").count, 2, "the conflict is told once")
        resolve(state, .keepMine)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent()), [url.lastPathComponent: "Later Edit"])
    }

    /// ADR 0013: a change to the live plan never changes the slide on air, so the song kept on disk waits until the service is opened again.
    func testKeepVersionOnDiskNeverChangesTheSongOnAir() throws {
        let (state, _, _) = try serviceInConflict()
        let url = try Library.open(state.libraryFolder).save(hymn)
        state.perform(.openLibrarySong(url))
        settle(state)
        state.perform(.nextSlide)
        let onAir = state.liveSlide, disk = SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Disk line"])])
        try Song(id: hymn.id, title: "Disk Hymn", language: "en", sections: [disk]).encoded().write(to: url)
        state.perform(.saveSong)
        settle(state, turns: 3)
        state.perform(.resolveConflict(hymn.id, .keepDisk))
        settle(state, turns: 4)
        XCTAssertNil(state.conflicts[hymn.id])
        XCTAssertEqual(state.liveSlide, onAir)
        XCTAssertEqual(state.program.songs[hymn.id]?.title, "Invented Hymn")
        XCTAssertEqual(state.alert?.title, Strings.text("Open the service again once it is off air to see the version kept."))
    }

    /// Scaling a presentation in conflict is refused, and Keep Version on Disk shows the version on disk in the service.
    func testKeepVersionOnDiskShowsThePresentationKeptInTheService() throws {
        let (state, _, _) = try serviceInConflict()
        let library = try Library.open(state.libraryFolder), media = MediaReference(path: "Media/a.png", sha256: String(repeating: "0", count: 64))
        let image = PresentationElement(id: "e1", kind: .image, frame: ThemeFrame(x: 0, y: 0, width: 1, height: 1), media: media, scaling: .fit)
        let deck = Presentation(title: "Invented Deck", slides: [PresentationSlide(id: "s1", elements: [image])]), deckURL = try library.save(deck)
        state.perform(.openService(try library.save(Plan(title: "Deck Service", date: "2026-11-15", items: [PlanItem(id: "d1", kind: .presentation, presentation: deck.id)]))))
        settle(state)
        try Presentation(id: deck.id, title: "Disk Deck", slides: deck.slides).encoded().write(to: deckURL)
        let name = deckURL.deletingPathExtension().deletingPathExtension().lastPathComponent + " (conflict 2099-01-01 000000).presentation.json"
        try Presentation(id: deck.id, title: "My Deck", slides: deck.slides).encoded().write(to: deckURL.deletingLastPathComponent().appendingPathComponent(name))
        state.perform(.openLibraryIndex)
        settle(state)
        let bytes = try Data(contentsOf: deckURL)
        state.perform(.setPresentationScaling(id: deck.id, .fill))
        settle(state, turns: 3)
        XCTAssertEqual(try Data(contentsOf: deckURL), bytes, "scaling a presentation in conflict is refused")
        state.perform(.resolveConflict(deck.id, .keepDisk))
        settle(state, turns: 4)
        XCTAssertEqual(state.program.presentations[deck.id]?.title, "Disk Deck")
    }

    /// A side that cannot be read is its own state, never a read that waits forever, and it is read again whenever the conflicts are listed.
    func testAVersionThatCannotBeReadIsReadAgainWhenTheConflictsAreListed() throws {
        let (state, url, _) = try serviceInConflict()
        let id = state.program.plan.id, conflict = try XCTUnwrap(state.conflicts[id]), copy = try Data(contentsOf: conflict.copy)
        try Data("not json".utf8).write(to: conflict.copy)
        state.perform(.compareConflict(id))
        settle(state)
        XCTAssertEqual(state.conflictVersions?.mine, .failed)
        guard case .version(.plan(let disk))? = state.conflictVersions?.disk else { return XCTFail("the version on disk is still read") }
        XCTAssertEqual(disk.title, "Disk")
        try copy.write(to: conflict.copy)
        try Data("not json".utf8).write(to: url)
        state.perform(.openLibraryIndex)
        settle(state, turns: 3)
        guard case .version(.plan(let mine))? = state.conflictVersions?.mine else { return XCTFail("read again") }
        XCTAssertEqual(mine.title, "My Edit")
        XCTAssertEqual(state.conflictVersions?.disk, .failed, "a file that cannot be read is not a file gone")
    }

    /// The compare view's two versions are read off the main thread; a request for another item drops an older read, and with the file gone
    /// only the operator's version is there.
    func testBothVersionsOfAConflictAreReadForTheCompareView() throws {
        let (state, _, _) = try serviceInConflict()
        let id = state.program.plan.id
        state.perform(.compareConflict(id))
        settle(state)
        XCTAssertEqual(state.conflictVersions?.conflict, state.conflicts[id])
        guard case .version(.plan(let disk))? = state.conflictVersions?.disk, case .version(.plan(let mine))? = state.conflictVersions?.mine else { return XCTFail("no versions") }
        XCTAssertEqual([disk.title, mine.title], ["Disk", "My Edit"])
        state.perform(.compareConflict(id))
        state.perform(.compareConflict(UUID()))
        settle(state)
        XCTAssertNil(state.conflictVersions, "the older read is dropped")
        let (removed, _, _) = try serviceInConflict(removed: true)
        removed.perform(.compareConflict(removed.program.plan.id))
        settle(removed)
        XCTAssertEqual(removed.conflictVersions?.disk, .gone)
        guard case .version(.plan(let restored))? = removed.conflictVersions?.mine else { return XCTFail("no version of the operator") }
        XCTAssertEqual(restored.title, "My Edit")
    }

    func testKeepBothRetriedAfterAFailureMakesOneNewService() throws {
        let (state, url, _) = try serviceInConflict(trashFailures: 1)
        resolve(state, .keepBoth)
        XCTAssertNotNil(state.conflicts[state.program.plan.id], "the copy could not go to the Trash")
        resolve(state, .keepBoth)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent()).values.sorted(), ["Disk", String(format: Strings.text("%@ (copy)"), "My Edit")])
        XCTAssertEqual(Array(try titles(in: trash).values), ["My Edit"])
    }

    func testKeepMyVersionNeverLeavesTheItemsPathWithoutAFile() throws {
        let (state, url, _) = try serviceInConflict { trashed in
            guard !trashed.lastPathComponent.contains("(conflict") else { return }
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: trashed.deletingLastPathComponent().path)
        }
        resolve(state, .keepMine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(try Plan.decode(from: Data(contentsOf: url)).title, "My Edit", "the path always holds a file")
    }

    /// A file holding another item at the path is never trashed; the operator's version goes beside it, also when retried after a failure.
    func testKeepMyVersionBesideAnotherItemResolvesOnRetry() throws {
        let (state, url, diagnostics) = try serviceInConflict(removed: true, trashFailures: 1)
        try Plan(title: "Other", date: "2026-11-15", items: []).encoded().write(to: url)
        resolve(state, .keepMine)
        XCTAssertNotNil(state.conflicts[state.program.plan.id])
        XCTAssertFalse(try journal(diagnostics).contains("conflictResolved"))
        resolve(state, .keepMine)
        XCTAssertEqual(state.conflicts, [:])
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertFalse(names.contains { $0.hasSuffix(".resolving") }, "\(names)")
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent())[url.lastPathComponent], "Other")
        XCTAssertEqual(Set(try titles(in: url.deletingLastPathComponent()).values), ["Other", "My Edit"])
        XCTAssertTrue(try journal(diagnostics).contains(#""activity":"restoreMine""#))
    }

    /// Going on air while a resolution runs keeps the service on air: it is not reopened, and a later save still goes through the check. Then,
    /// on air, only Keep My Version resolves it.
    func testGoingOnAirBeforeAResolutionAppliesKeepsTheServiceOnAir() throws {
        let (state, url, _) = try serviceInConflict()
        state.perform(.resolveConflict(state.program.plan.id, .keepDisk))
        state.perform(.nextSlide)
        settle(state, turns: 6)
        XCTAssertTrue(state.isOnAir)
        XCTAssertEqual(state.program.plan.title, "My Edit")
        XCTAssertEqual(state.alert?.title, Strings.text("Open the service again once it is off air to see the version kept."))
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent())[url.lastPathComponent], "Disk", "the resolved file is not overwritten")
        XCTAssertTrue(state.waitsForOffAir(state.program.plan.id))
        for choice in [ConflictChoice.keepDisk, .keepBoth] { resolve(state, choice) }
        XCTAssertEqual(state.alert?.title, Strings.text("Resolve this conflict after the service is off air."))
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent()).count, 2, "nothing changed")
        resolve(state, .keepMine)
        XCTAssertTrue(state.isOnAir)
        XCTAssertEqual(state.conflicts, [:])
    }

    func testWithoutATrashTheDiscardedFileGoesOutsideTheLibrary() throws {
        let (state, _, _) = try serviceInConflict(trashFailures: .max)
        resolve(state, .keepDisk)
        XCTAssertEqual(state.conflicts, [:])
        let kept = discarded.appendingPathComponent(try Library.open(state.libraryFolder).id.uuidString.lowercased())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: kept, includingPropertiesForKeys: nil).map { try Plan.decode(from: Data(contentsOf: $0)).title }, ["My Edit"])
    }

    private func line(_ song: Song) -> String? { song.sections.first?.lines.first?.text["en"] }

    /// A song in conflict: edited to "My line" in the app and changed to "Disk line" outside it, then saved. Returns its file.
    private func songInConflict(_ state: AppState) throws -> URL {
        let url = try Library.open(state.libraryFolder).save(hymn)
        state.perform(.openLibrarySong(url))
        settle(state)
        state.perform(.setLines(sectionID: "v1", lines: ["My line"]))
        try Song(id: hymn.id, title: "Disk Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Disk line"])])]).encoded().write(to: url)
        state.perform(.saveSong)
        settle(state, turns: 3)
        XCTAssertNotNil(state.conflicts[hymn.id])
        return url
    }

    /// Keep My Version after the song was opened again from its file shows the version kept, so the next save never writes the disk version back.
    func testKeepMyVersionAfterReopeningTheSongKeepsMyVersion() throws {
        let (state, _, _) = try serviceInConflict()
        let url = try songInConflict(state)
        state.perform(.openLibrarySong(url))
        settle(state)
        state.perform(.resolveConflict(hymn.id, .keepMine))
        settle(state, turns: 4)
        XCTAssertEqual(line(state.song), "My line")
        XCTAssertEqual(state.program.songs[hymn.id].flatMap(line), "My line", "the service shows it too")
        state.perform(.saveSong)
        settle(state, turns: 3)
        XCTAssertEqual(line(try Song.decode(from: Data(contentsOf: url))), "My line")
    }

    /// The same for a service opened again from its file.
    func testKeepMyVersionAfterReopeningTheServiceKeepsMyVersion() throws {
        let (state, url, _) = try serviceInConflict()
        state.perform(.openService(url))
        settle(state)
        resolve(state, .keepMine)
        XCTAssertEqual(state.program.plan.title, "My Edit")
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent())[url.lastPathComponent], "My Edit")
    }

    /// On air, the reopened service stays as it is, and saving it is refused until it is opened again, so it never writes over the version kept.
    func testKeepMyVersionOnAirNeverLetsTheReopenedServiceWriteOverIt() throws {
        let (state, url, _) = try serviceInConflict()
        state.perform(.openService(url))
        settle(state)
        state.perform(.nextSlide)
        resolve(state, .keepMine)
        XCTAssertEqual(state.program.plan.title, "Disk", "what is on air stays")
        state.perform(.saveService)
        settle(state, turns: 3)
        XCTAssertEqual(try titles(in: url.deletingLastPathComponent())[url.lastPathComponent], "My Edit")
        XCTAssertEqual(state.alert?.title, Strings.text("Open the service again once it is off air to see the version kept."))
    }

    /// A background chosen while the conflicting save runs is refused, never kept only in memory, and the operator is told.
    func testABackgroundChosenWhileTheConflictingSaveRunsIsRefused() throws {
        let (state, _, _) = try serviceInConflict()
        let url = try Library.open(state.libraryFolder).save(hymn)
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("ConflictResolutionTests-\(UUID().uuidString).png")
        addTeardownBlock { try? FileManager.default.removeItem(at: image) }
        try Data("invented image".utf8).write(to: image)
        state.perform(.openLibrarySong(url))
        settle(state)
        try Song(id: hymn.id, title: "Disk Hymn", language: "en", sections: hymn.sections).encoded().write(to: url)
        state.perform(.saveSong)
        state.fileQueue.sync {}
        let started = expectation(description: "the save's write is queued")
        DispatchQueue.main.async { started.fulfill() }
        wait(for: [started], timeout: 10)
        state.perform(.setSongBackground(section: nil, file: image))
        settle(state, turns: 4)
        let copy = try XCTUnwrap(state.conflicts[hymn.id]).copy
        XCTAssertEqual(try Song.decode(from: Data(contentsOf: copy)).backgrounds, state.song.backgrounds)
        XCTAssertEqual(state.alert?.title, Strings.text("Resolve the conflict in Prepare before you change this item."))
    }

    /// Keep Both with a file on disk that cannot be read keeps the open service: it is the side kept beside the new copy.
    func testKeepBothWithAnUnreadableFileKeepsTheOpenService() throws {
        let (state, url, _) = try serviceInConflict()
        try Data("not json".utf8).write(to: url)
        resolve(state, .keepBoth)
        XCTAssertEqual(state.conflicts, [:])
        XCTAssertEqual(state.program.plan.title, "My Edit")
    }
}
