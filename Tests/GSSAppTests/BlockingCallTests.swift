import Foundation
import XCTest

/// ADR 0012, "Enforcement": the known blocking calls in the sources of `GSSApp`, outside comments, are only those reviewed here.
/// It is a text check, not a proof: it counts calls by file and cannot see which thread a line runs on, so each count was read and given a reason.
final class BlockingCallTests: XCTestCase {
    /// The known blocking calls, by name, and the text that finds them.
    private let calls: [(name: String, pattern: String)] = [
        ("Data(contentsOf:)", #"Data\(contentsOf:"#),
        ("SaveCheck.read(from:)", #"\.read\(from:"#),
        ("write(to:)", #"write\(to:"#),
        ("Library.open", #"Library\.open\("#),
        ("a semaphore wait", #"DispatchSemaphore|\.wait\("#),
        ("a queue's sync, such as fileQueue.sync", #"\.sync\s*[{(]"#),
        ("a file opened for writing", #"FileHandle\(forWritingTo:"#),
    ]

    /// Each reviewed call: its file in `Sources/GSSApp`, the call, how many times it appears, and why it is there. The counts of a file and call add up.
    private let reviewed: [(file: String, call: String, count: Int, reason: String)] = [
        ("Diagnostics.swift", "a file opened for writing", 1, "DiagnosticJournal.write appends an event on the journal's own queue (ADR 0014)"),
        ("AppState.swift", "Data(contentsOf:)", 3, "reads songs, presentations and templates added to or starting a service, in readInOrder or loadService closures, on fileQueue"),
        ("ConflictView.swift", "Data(contentsOf:)", 1, "ConflictVersions.read, run only by compareConflict in a readInOrder closure and by resolveConflict in a write closure, on fileQueue"),
        ("AppState.swift", "SaveCheck.read(from:)", 4, "reads the songs and services the operator opens, including the one Resume Service reads again, and the files of the songs and presentations of a service, in readInOrder or loadService closures, on fileQueue"),
        ("AppState.swift", "Library.open", 9, "in readFiles, readInOrder, loadService and write closures, on fileQueue"),
        ("AppState.swift", "Library.open", 1, "chosenLibrary, run by loadPresentations and loadPlans on fileQueue and by loadMedia on mediaQueue"),
        ("AppState.swift", "Library.open", 1, "importMedia, on mediaQueue"),
        ("AppState.swift", "Library.open", 1, "openLibraryIndex, on indexQueue"),
        ("AppState.swift", "a queue's sync, such as fileQueue.sync", 1, "importMedia waits for fileQueue from mediaQueue; no fileQueue job waits for mediaQueue"),
        ("AppState.swift", "a queue's sync, such as fileQueue.sync", 1,
         "on main by design: write(waiting:) is the Save of the modal question before a service is replaced or the app quits (S1c)"),
        ("AppState.swift", "write(to:)", 1, "keepDraft writes a song's draft in a write closure, on fileQueue (ADR 0013, section 2)"),
        ("LiveMeasurement.swift", "write(to:)", 1, "writes the report in a detached task, off the main actor"),
        ("LiveMeasurement.swift", "Library.open", 1, "inspect is a nonisolated helper run in a detached task"),
        ("ProblemReport.swift", "write(to:)", 1, "build writes system.txt; AppDelegate.reportProblem runs build on a global utility queue (ADR 0014)"),
        ("ProblemReport.swift", "a queue's sync, such as fileQueue.sync", 1, "build copies the journal on the journal's queue, from the same utility queue"),
        ("Recovery.swift", "Data(contentsOf:)", 1, "Recovery.init reads the last position on the recovery store's own queue (ADR 0013)"),
        ("Recovery.swift", "write(to:)", 1, "Recovery.write writes the position and the marker on the recovery store's own queue (ADR 0013)"),
        ("SongFile.swift", "Data(contentsOf:)", 1, "SongFile.open, run by the openSongFile command in a readInOrder closure, on fileQueue"),
    ]

    func testKnownBlockingCallsAppearOnlyWhereReviewed() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GSSApp")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty, "no sources found in \(sources.path)")
        var allowed: [String: Int] = [:]
        for entry in reviewed { allowed["\(entry.file)|\(entry.call)", default: 0] += entry.count }
        for file in files {
            let code = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines).map(Self.withoutComment).joined(separator: "\n")
            let name = String(file.path.dropFirst(sources.path.count + 1))
            for call in calls {
                let found = try NSRegularExpression(pattern: call.pattern).numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
                let expected = allowed["\(name)|\(call.name)"] ?? 0
                XCTAssertEqual(found, expected, found > expected ? """
                    Sources/GSSApp/\(name) has \(found) × \(call.name), \(expected) reviewed. A new blocking call must not run on the main actor (ADR 0012, rule 3): \
                    move it to fileQueue, mediaQueue, indexQueue or a nonisolated helper; if it already runs off the main actor, add it to `reviewed` in \
                    BlockingCallTests.swift with the reason.
                    """ : """
                    Sources/GSSApp/\(name) has \(found) × \(call.name), \(expected) reviewed. A reviewed call was removed or moved: lower its count in \
                    `reviewed` in BlockingCallTests.swift, so the list keeps describing the code.
                    """)
            }
        }
    }

    func testCommentsAreIgnored() {
        XCTAssertEqual(Self.withoutComment("    /// Reads with Data(contentsOf:)."), "    ")
        XCTAssertEqual(Self.withoutComment(#"let a = "x // y" // Library.open(f)"#), #"let a = "x // y" "#)
    }

    /// A line without its `//` comment; a `//` inside a string literal stays.
    private static func withoutComment(_ line: String) -> String {
        var inString = false, previous: Character = " "
        for index in line.indices {
            let character = line[index]
            if character == "\"", previous != "\\" { inString.toggle() }
            if !inString, character == "/", previous == "/" { return String(line[..<line.index(before: index)]) }
            previous = character
        }
        return line
    }
}
