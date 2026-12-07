import GSSCore
import GSSLibrary
import XCTest

/// ADR 0013, section 2: with a `SaveCheck`, a save never overwrites a song, plan or presentation file changed, removed or never read; the
/// item goes to a conflict copy beside it. Every text here is invented.
final class SaveCheckTests: XCTestCase {
    private func library() throws -> Library {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SaveCheckTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return try Library.open(folder)
    }

    /// Runs a save expected to conflict and returns its copy.
    private func conflictCopy(_ save: () throws -> URL) throws -> URL {
        do { _ = try save() } catch let conflict as SaveConflict { return conflict.copy }
        XCTFail("the save did not conflict")
        throw CocoaError(.fileWriteUnknown)
    }

    func testASongChangedElsewhereIsKeptAndTheSaveGoesToACopyUntilReopened() throws {
        let library = try library(), check = SaveCheck()
        var song = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])
        let url = try library.save(song, checking: check)
        song.title = "Edited Hymn"
        XCTAssertEqual(try library.save(song, checking: check), url, "a file unchanged since written is saved over")
        let bytes = try Song(id: song.id, title: "Changed Elsewhere", language: "en", sections: song.sections).encoded()
        try bytes.write(to: url)
        let copy = try conflictCopy { try library.save(song, checking: check) }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try Song.decode(from: Data(contentsOf: copy)), song)
        let base = url.deletingPathExtension().deletingPathExtension().lastPathComponent
        XCTAssertNotNil(copy.lastPathComponent.range(of: #"^\#(base) \(conflict \d{4}-\d{2}-\d{2} \d{6}\)\.song\.json$"#, options: .regularExpression), copy.lastPathComponent)
        XCTAssertEqual(try library.songs().songs.map(\.song.id), [song.id, song.id], "the library lists both files with the same id")
        check.record(try check.read(from: url), of: url, id: song.id)
        XCTAssertEqual(try library.save(song, existingFile: copy, checking: check), url, "the file reopened wins over another file holding the id")
        XCTAssertEqual(try Song.decode(from: Data(contentsOf: url)), song)
    }

    func testAPlanFileNeverReadOrRemovedIsNotWrittenAndEachSaveInConflictIsItsOwnCopy() throws {
        let library = try library(), check = SaveCheck(), plan = Plan(title: "Invented", date: "2026-11-15", items: [])
        let url = try library.save(plan), edited = Plan(id: plan.id, title: "Edited Invented", date: "2026-11-15", items: [])
        let never = try conflictCopy { try library.save(edited, checking: check) }
        XCTAssertEqual(try library.loadPlan(at: url), plan, "a file never read is not overwritten")
        check.record(try check.read(from: url), of: url, id: plan.id)
        try FileManager.default.removeItem(at: url)
        let copies = [never, try conflictCopy { try library.save(edited, checking: check) }, try conflictCopy { try library.save(edited, checking: check) }]
        XCTAssertEqual(Set(copies).count, 2, "a conflict after a new read gets its own name, even within one second; a save still in conflict rewrites it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "a removed file is not written again")
        XCTAssertEqual(try library.plans().plans.map(\.plan), [edited, edited])
    }

    func testScalingEditsThePresentationAsReadAndAConflictKeepsItsFile() throws {
        let library = try library(), check = SaveCheck(), media = MediaReference(path: "Media/a.png", sha256: String(repeating: "0", count: 64))
        let image = PresentationElement(id: "e1", kind: .image, frame: ThemeFrame(x: 0, y: 0, width: 1, height: 1), media: media, scaling: .fit)
        let deck = Presentation(title: "Invented Deck", slides: [PresentationSlide(id: "s1", elements: [image])])
        let url = try library.save(deck)
        XCTAssertEqual(try library.setScaling(.fill, ofPresentation: deck.id, checking: check)?.slides[0].elements[0].scaling, .fill, "the file it read is its own")
        let outside = try Presentation(id: deck.id, title: "Edited Deck", slides: deck.slides).encoded()
        try outside.write(to: url)
        XCTAssertTrue(try conflictCopy { try library.save(deck, checking: check) }.lastPathComponent.hasSuffix(".presentation.json"))
        XCTAssertEqual(try Data(contentsOf: url), outside)
    }
}
