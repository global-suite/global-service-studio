import Foundation
import XCTest
@testable import GSSApp

/// ADR 0014, section 4: Help > Report a Problem builds a zip on the Mac. Every text here is invented.
final class ProblemReportTests: XCTestCase {
    private let files = FileManager.default

    private func temporaryFolder() throws -> URL {
        let folder = files.temporaryDirectory.appendingPathComponent("ProblemReportTests-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// The paths inside the zip, relative to its single top folder, and that folder.
    private func contents(of zip: URL) throws -> (names: Set<String>, folder: URL) {
        let out = try temporaryFolder(), unzip = Process()
        (unzip.executableURL, unzip.arguments) = (URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, out.path])
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: out.path), [zip.deletingPathExtension().lastPathComponent], "one folder named as the zip")
        let folder = out.appendingPathComponent(zip.deletingPathExtension().lastPathComponent)
        return (Set(try files.contentsOfDirectory(atPath: folder.path)), folder)
    }

    func testTheReportHoldsTheFactsTheJournalAndOnlyThisAppsRecentCrashReports() throws {
        let root = try temporaryFolder(), crashes = root.appendingPathComponent("Crashes"), destination = root.appendingPathComponent("Downloads")
        let journal = DiagnosticJournal(folder: root.appendingPathComponent("Journal"), maxFileSize: 1_000_000, maxFiles: 5)
        journal.append(DiagnosticEvent(name: "launched"))
        journal.queue.sync {}
        try Data("{\"name\":\"older\"}\n".utf8).write(to: journal.folder.appendingPathComponent("journal.1.jsonl"))
        try Data("not the journal".utf8).write(to: journal.folder.appendingPathComponent("notes.txt"))
        try files.createDirectory(at: crashes, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for (name, age) in [("GlobalServiceStudio-recent.ips", 1.0), ("GlobalServiceStudio-old.ips", 31), ("OtherApp-recent.ips", 1)] {
            let file = crashes.appendingPathComponent(name)
            try Data("invented report".utf8).write(to: file)
            try files.setAttributes([.modificationDate: now.addingTimeInterval(-age * 86_400)], ofItemAtPath: file.path)
        }

        let zip = try ProblemReport.build(facts: "invented facts", journal: journal, crashReports: crashes, into: destination, now: now)

        XCTAssertEqual(zip.deletingLastPathComponent().standardizedFileURL, destination.standardizedFileURL)
        XCTAssertEqual(zip.lastPathComponent, "GlobalServiceStudio-Report-20270115-080000.zip")
        let (names, folder) = try contents(of: zip)
        XCTAssertEqual(names, ["system.txt", "journal.jsonl", "journal.1.jsonl", "GlobalServiceStudio-recent.ips"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("system.txt"), encoding: .utf8), "invented facts")
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent("journal.jsonl"), encoding: .utf8).contains("\"name\":\"launched\""))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: journal.folder.path).sorted(), ["journal.1.jsonl", "journal.jsonl", "notes.txt"], "the journal stays")
    }

    func testTheReportIsBuiltWithoutAJournalOrCrashReports() throws {
        let root = try temporaryFolder()
        let zip = try ProblemReport.build(facts: "invented facts", journal: nil, crashReports: root.appendingPathComponent("Missing"), into: root)
        XCTAssertEqual(try contents(of: zip).names, ["system.txt"])
    }

    func testAReportThatCannotBeWrittenThrowsAndLeavesNoZip() throws {
        let root = try temporaryFolder(), blocked = root.appendingPathComponent("Blocked")
        try Data().write(to: blocked) // a file where the destination folder should be
        XCTAssertThrowsError(try ProblemReport.build(facts: "invented facts", journal: nil, crashReports: root, into: blocked))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), ["Blocked"])
    }

    /// The facts name the app, the system and the hardware, and nothing of the person or the Mac's name.
    @MainActor func testTheSystemFactsNameNoPersonOrComputer() {
        let facts = ProblemReport.systemFacts()
        for label in ["App:", "macOS:", "Architecture:", "Model:", "Memory:", "Displays:", "Language:"] { XCTAssertTrue(facts.contains(label), label) }
        XCTAssertFalse(facts.contains(NSHomeDirectory()))
        XCTAssertFalse(facts.contains(ProcessInfo.processInfo.hostName))
    }
}
