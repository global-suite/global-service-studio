import GSSCore
import GSSLibrary
import XCTest
@testable import GSSApp

/// ADR 0013, section 2 (issue #184): the items in conflict are listed from the conflict copies on disk, and each resolution leaves exactly the
/// expected files, the discarded version in the Trash, here a test folder. Every text here is invented.
@MainActor final class ConflictResolutionTests: XCTestCase {
    private var trash: URL!

    /// A state with a new library and its own journal whose service is in conflict: its file changed to "Disk" outside the app, or removed, then
    /// the service saved as "My Edit".
    private func serviceInConflict(removed: Bool = false) throws -> (AppState, URL, Diagnostics) {
        _ = TestHome.folder
        let journal = FileManager.default.temporaryDirectory.appendingPathComponent("ConflictResolutionTests-\(UUID().uuidString)")
        let folder = journal.appendingPathExtension("library"), trash = journal.appendingPathExtension("trash")
        addTeardownBlock { for url in [journal, folder, trash] { try? FileManager.default.removeItem(at: url) } }
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        self.trash = trash
        let diagnostics = Diagnostics(folder: journal)
        let state = AppState(settings: nil, diagnostics: diagnostics, trash: { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) })
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let url = try Library.open(folder).save(Plan(title: "Invented", date: "2026-11-15", items: []))
        state.perform(.openService(url))
        settle(state)
        if removed { try FileManager.default.removeItem(at: url) } else { try Plan(id: state.program.plan.id, title: "Disk", date: "2026-11-15", items: []).encoded().write(to: url) }
        state.perform(.setServiceInfo(title: "My Edit", date: "2026-11-15"))
        state.perform(.saveService)
        settle(state, turns: 3)
        return (state, url, diagnostics)
    }

    /// The plan titles in a folder, by file name.
    private func titles(in folder: URL) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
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
        let library = try Library.open(state.libraryFolder), check = SaveCheck()
        let song = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])
        try Song(id: song.id, title: "Disk", language: "en", sections: song.sections).encoded().write(to: try library.save(song, checking: check))
        XCTAssertThrowsError(try library.save(song, checking: check))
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
        let song = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])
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
    }
}
