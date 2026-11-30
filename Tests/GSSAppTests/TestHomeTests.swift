import Foundation
import GSSLibrary
import XCTest
@testable import GSSApp

/// The home folder of the test process, a new temporary folder, so `AppSettings.defaultLibraryFolder`, where a state is until a folder is chosen,
/// is never the operator's `~/Documents/Global Service Studio Library` (S1e; an earlier run wrote there). Foundation takes `CFFIXED_USER_HOME`
/// as the home folder; it is set once, before the first state a test makes.
enum TestHome {
    static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GSSTestHome-\(UUID().uuidString)")
        setenv("CFFIXED_USER_HOME", folder.path, 1)
        // Checked before any state exists, so a Foundation that ignored the variable stops the run before a test can write anywhere.
        precondition(AppSettings.defaultLibraryFolder.path.hasPrefix(folder.path), "tests would use \(AppSettings.defaultLibraryFolder.path)")
        return folder
    }()
}

extension AppState {
    /// `AppState()` in these tests: a state without settings, as before, in `TestHome`. Declared in this module, it is the one `AppState()` calls;
    /// a helper that makes a state with arguments reads `TestHome.folder` first.
    convenience init() {
        _ = TestHome.folder
        self.init(settings: nil)
    }
}

/// No test writes into the operator's library: a state whose folder is not chosen yet is in the test home.
@MainActor final class TestHomeTests: XCTestCase {
    func testASaveAskedForBeforeTheChosenFolderOpensNeverTouchesTheOperatorsDocuments() throws {
        let home = String(cString: try XCTUnwrap(getpwuid(getuid())?.pointee.pw_dir))
        let state = AppState(), unchosen = state.libraryFolder
        guard !unchosen.path.hasPrefix(home + "/"), unchosen.path.hasPrefix(FileManager.default.temporaryDirectory.path) else {
            return XCTFail("A state without a chosen folder is in \(unchosen.path), the operator's library; nothing was saved.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TestHomeTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        state.perform(.chooseLibraryFolder(folder))
        state.perform(.saveSong)
        settle(state)
        XCTAssertEqual(try Library.open(folder).songs().songs.map(\.song.id), [state.song.id], "the save goes to the folder chosen before it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: unchosen.path), "nothing is written where the state was before the choice")
    }
}
