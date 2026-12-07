import GSSCore
import GSSLibrary
import XCTest
@testable import GSSApp

/// ADR 0013, section 2 (issue #184): a save never overwrites a library file changed or removed outside the app; the app's version goes to a
/// conflict copy beside it, and the operator is told. Every text here is invented.
@MainActor final class SaveConflictTests: XCTestCase {
    /// A state in `TestHome` with a new library, its own journal, and a service saved in the library and opened from it.
    private func openedService() throws -> (AppState, URL, Diagnostics) {
        _ = TestHome.folder
        let journal = FileManager.default.temporaryDirectory.appendingPathComponent("SaveConflictTests-\(UUID().uuidString)"), folder = journal.appendingPathExtension("library")
        addTeardownBlock { for url in [journal, folder] { try? FileManager.default.removeItem(at: url) } }
        let diagnostics = Diagnostics(folder: journal), state = AppState(settings: nil, diagnostics: diagnostics)
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let url = try Library.open(folder).save(Plan(title: "Invented", date: "2026-11-15", items: []))
        state.perform(.openService(url))
        settle(state)
        return (state, url, diagnostics)
    }

    private func writeOutside(_ item: Data, _ url: URL) throws -> Data { try item.write(to: url); return item }

    private func save(_ state: AppState, title: String) {
        state.perform(.setServiceInfo(title: title, date: "2026-11-15"))
        state.perform(.saveService)
        settle(state, turns: 3)
    }

    /// The files beside `file` named as its conflict copies, with the same kind extension.
    private func copies(of file: URL) throws -> [URL] {
        let base = file.deletingPathExtension().deletingPathExtension().lastPathComponent, kind = ".\(file.deletingPathExtension().pathExtension).\(file.pathExtension)"
        return try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("\(base) (conflict ") && $0.lastPathComponent.hasSuffix(")\(kind)") }
    }

    private func journal(_ diagnostics: Diagnostics) throws -> String {
        let journal = try XCTUnwrap(diagnostics.journal)
        journal.queue.sync {}
        return try String(contentsOf: journal.folder.appendingPathComponent("journal.jsonl"), encoding: .utf8)
    }

    func testAChangedFileIsNeverOverwrittenUntilTheServiceIsReopened() throws {
        let (state, url, diagnostics) = try openedService()
        let outside = try writeOutside(Plan(id: state.program.plan.id, title: "Changed Elsewhere", items: []).encoded(), url)
        save(state, title: "First Edit")
        XCTAssertEqual(try Data(contentsOf: url), outside, "the file changed elsewhere is untouched")
        let copy = try XCTUnwrap(try copies(of: url).first)
        XCTAssertEqual(try Plan.decode(from: Data(contentsOf: copy)), state.program.plan)
        XCTAssertEqual(state.alert, AppAlert(title: Strings.text("The service was changed outside the app."), message: String(
            format: Strings.text("The file was not overwritten. Your version was saved in the same folder as “%@”."), copy.lastPathComponent)))
        XCTAssertFalse(state.hasUnsavedServiceChanges, "the operator's version is saved, in the copy")
        let events = try journal(diagnostics)
        XCTAssertTrue(events.contains(#""kind":"service","name":"saveConflict""#), events)
        XCTAssertFalse(events.contains("Edit") || events.contains("Invented") || events.contains("conflict "), "no title or path")
        save(state, title: "Second Edit")
        XCTAssertEqual(try Data(contentsOf: url), outside, "a second save in conflict does not touch it either")
        XCTAssertEqual(Set(try copies(of: url).map { try Plan.decode(from: Data(contentsOf: $0)).title }), ["First Edit", "Second Edit"])
        state.perform(.openService(url))
        settle(state)
        save(state, title: "After Reopening")
        XCTAssertEqual(try Plan.decode(from: Data(contentsOf: url)), state.program.plan, "once reopened, the file is saved over")
        XCTAssertEqual(try copies(of: url).count, 2)
    }

    func testARemovedFileIsNotWrittenAgain() throws {
        let (state, url, _) = try openedService()
        try FileManager.default.removeItem(at: url)
        save(state, title: "Edited Invented")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count, 1, "only the copy")
        XCTAssertEqual(try copies(of: url).map { try Plan.decode(from: Data(contentsOf: $0)) }, [state.program.plan])
        XCTAssertEqual(state.alert?.title, Strings.text("The service was changed outside the app."))
    }

    /// The service opened at launch is named as the folder listing names it, through any symbolic link of the folder, and is still its file.
    func testASaveWithoutAnExternalChangeOverwritesTheFile() throws {
        let (state, url, _) = try openedService()
        state.perform(.openLaunchService)
        settle(state)
        save(state, title: "Edited Invented")
        XCTAssertEqual(try Plan.decode(from: Data(contentsOf: url)), state.program.plan)
        XCTAssertNil(state.alert, "no conflict")
    }

    func testASongChangedOutsideTheAppIsSavedAsACopy() throws {
        let (state, _, diagnostics) = try openedService()
        let song = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])
        let url = try Library.open(state.libraryFolder).save(song)
        state.perform(.openLibrarySong(url))
        settle(state)
        let outside = try writeOutside(Song(id: song.id, title: "Changed Elsewhere", language: "en", sections: song.sections).encoded(), url)
        state.perform(.setLines(sectionID: "v1", lines: ["Edited invented line"]))
        state.perform(.saveSong)
        settle(state, turns: 3)
        XCTAssertEqual(try Data(contentsOf: url), outside)
        XCTAssertEqual(try copies(of: url).map { try Song.decode(from: Data(contentsOf: $0)) }, [state.song])
        XCTAssertEqual(state.alert?.title, Strings.text("The song was changed outside the app."))
        XCTAssertTrue(try journal(diagnostics).contains(#""kind":"song","name":"saveConflict""#))
    }

    /// The Save of the question before the service is replaced or the app quits: a conflict is saved elsewhere, not a failed write.
    func testASaveThatWaitsTreatsAConflictAsSavedElsewhere() throws {
        let (state, url, _) = try openedService()
        let outside = try writeOutside(Plan(id: state.program.plan.id, title: "Changed Elsewhere", items: []).encoded(), url)
        state.perform(.setServiceInfo(title: "Edited Invented", date: "2026-11-15"))
        state.saveService(waiting: true)
        XCTAssertFalse(state.hasUnsavedServiceChanges, "the replacement or the quit goes ahead")
        XCTAssertEqual(state.alert?.title, Strings.text("The service was changed outside the app."))
        XCTAssertEqual(try Data(contentsOf: url), outside)
        XCTAssertEqual(try copies(of: url).count, 1)
        var finished: [Bool] = []
        state.finishWrites { finished.append($0) }
        settle(state)
        XCTAssertEqual(finished, [true], "a conflict is not a failed write, so it does not keep the app open")
    }
}
