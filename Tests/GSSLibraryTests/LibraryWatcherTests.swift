import CoreServices
import GSSCore
@testable import GSSLibrary
import XCTest

/// ADR 0007, rules 2 and 4: the library folder is watched with FSEvents, and the app's own writes are recognised by their content hash.
/// Every text here is invented.
final class LibraryWatcherTests: XCTestCase {
    private func library() throws -> Library {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryWatcherTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return try Library.open(folder)
    }

    /// A real FSEvents stream on a temporary folder; its latency is tolerated by waiting up to 10 seconds.
    func testAFileWrittenInTheFolderIsReportedOffTheMainThread() throws {
        let library = try library(), file = library.songsFolder.appendingPathComponent("invented.song.json")
        let reported = expectation(description: "the file is reported")
        reported.assertForOverFulfill = false
        let watcher = try XCTUnwrap(LibraryWatcher(folder: library.folder, latency: 0.05) { change in
            XCTAssertFalse(Thread.isMainThread)
            if case .files(let files) = change, files.contains(where: { $0.lastPathComponent == file.lastPathComponent }) { reported.fulfill() }
        })
        try Data("invented".utf8).write(to: file)
        wait(for: [reported], timeout: 10)
        watcher.stop()
    }

    func testOwnWritesAreRecognisedByTheirHashAndOtherChangesAreNot() throws {
        let library = try library(), check = SaveCheck()
        let song = Song(title: "Invented Hymn", language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: [SongLine(text: ["en": "Invented line"])])])
        let url = try library.save(song, checking: check)
        XCTAssertNil(check.change(of: url), "the app's own write")
        let outside = try Song(id: song.id, title: "Changed Elsewhere", language: "en", sections: song.sections).encoded()
        try outside.write(to: url)
        let changed = try XCTUnwrap(check.change(of: url))
        XCTAssertEqual(changed.read?.data, outside)
        XCTAssertEqual(changed.id, song.id, "the item last written there")
        try FileManager.default.removeItem(at: url)
        let gone = try XCTUnwrap(check.change(of: url))
        XCTAssertNil(gone.read)
        XCTAssertEqual(gone.id, song.id)
        let other = library.songsFolder.appendingPathComponent("other.song.json")
        try outside.write(to: other)
        XCTAssertNil(try XCTUnwrap(check.change(of: other)).id, "a file the app never read or wrote")
    }

    /// R3-005: dropped events, a subfolder to scan again or the folder moved mean a rescan; other events report their files.
    func testDroppedEventsAndAMovedFolderAreARescan() {
        let files = LibraryWatcher.change(flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)], paths: ["/invented/a.song.json"])
        XCTAssertEqual(files, .files([URL(fileURLWithPath: "/invented/a.song.json")]))
        for flag in [kFSEventStreamEventFlagUserDropped, kFSEventStreamEventFlagKernelDropped, kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagRootChanged] {
            XCTAssertEqual(LibraryWatcher.change(flags: [0, FSEventStreamEventFlags(flag)], paths: ["/invented/a.song.json", "/invented"]), .rescan, "\(flag)")
        }
    }
}
