import Foundation
import GSSCore
import os

/// One operator-level event of the journal (ADR 0014): an action name and a few fields that never identify a church. It never holds a title,
/// words, a file's contents or a path; `item` is a plan item's, song's or plan's id, and texts are fixed English names of commands and alerts.
struct DiagnosticEvent: Codable, Equatable, Sendable {
    var time = Date()
    var name: String
    var kind, item: String?
    var slide: Int?, ms: Double?
    var output, activity, error: String?
}

/// The single owner of the app's logs, its event journal and its main-thread watchdog (ADR 0014). Nothing it records leaves the Mac.
public final class Diagnostics: Sendable {
    /// The fixed `os.Logger` categories of the subsystem `GlobalServiceStudio`.
    enum Category: String, Sendable { case app, library, output, media, `import` }

    /// `~/Library/Application Support/GlobalServiceStudio/Diagnostics`, outside the library folder, so no sync tool copies it.
    static let defaultFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("GlobalServiceStudio/Diagnostics")

    static func logger(_ category: Category) -> Logger { Logger(subsystem: "GlobalServiceStudio", category: category.rawValue) }

    /// The journal; nil only logs.
    let journal: DiagnosticJournal?
    /// Pings the main thread every 50 ms; each answer later than 100 ms is logged and journaled with the command performed last, and a ping
    /// still unanswered after `hangThreshold` seconds is journaled once as a hang while the main thread is still blocked.
    let watchdog: MainThreadWatchdog

    public init(folder: URL?, maxFileSize: Int = 1_000_000, maxFiles: Int = 5, hangThreshold: TimeInterval = 2) {
        let journal = folder.map { DiagnosticJournal(folder: $0, maxFileSize: maxFileSize, maxFiles: maxFiles) }
        self.journal = journal
        watchdog = MainThreadWatchdog(hangThreshold: hangThreshold, onStall: { stall in
            Self.logger(.app).warning("main thread stalled \(Int(stall.durationMs)) ms after \(stall.activity, privacy: .public)")
            journal?.append(DiagnosticEvent(name: "stall", ms: stall.durationMs.rounded(), activity: stall.activity))
        }, onHang: { hang in
            Self.logger(.app).error("main thread not answering for \(Int(hang.durationMs)) ms after \(hang.activity, privacy: .public)")
            journal?.append(DiagnosticEvent(name: "hang", ms: hang.durationMs.rounded(), activity: hang.activity))
        })
    }

    func record(_ event: DiagnosticEvent, _ category: Category) {
        Self.logger(category).notice("\(event.name, privacy: .public) \(event.kind ?? "", privacy: .public) \(event.item ?? "", privacy: .public)")
        journal?.append(event)
    }

    /// Logs the cause of a failure about to become an alert and journals it by the alert's English title and the error's type, domain and code,
    /// and those of the error under it. The description can name a file, so it is only logged, private.
    func failed(_ alert: String, _ error: any Error, _ category: Category) {
        let type = String(reflecting: Swift.type(of: error)), error = error as NSError, under = error.userInfo[NSUnderlyingErrorKey] as? NSError
        let code = "\(type) \(error.domain) \(error.code)" + (under.map { " under \($0.domain) \($0.code)" } ?? "")
        Self.logger(category).error("\(alert, privacy: .public) \(code, privacy: .public): \(error.localizedDescription)")
        journal?.append(DiagnosticEvent(name: "failed", activity: alert, error: code))
    }
}

/// Appends events as JSON lines to `journal.jsonl` on its own serial queue, never the main thread or `fileQueue`, so a slow library cannot
/// delay it. A file that would pass `maxFileSize` moves to `journal.1.jsonl`, the older ones move up, and `maxFiles` files are kept.
/// A write that fails is dropped and logged once until a write succeeds again; the app never sees it.
final class DiagnosticJournal: Sendable {
    let folder: URL
    let queue = DispatchQueue(label: "GSS diagnostics journal", qos: .utility)
    private let maxFileSize: Int, maxFiles: Int
    /// Whether the current run of failed writes was logged; internal so the tests can read it.
    let failureLogged = OSAllocatedUnfairLock(initialState: false)

    init(folder: URL, maxFileSize: Int, maxFiles: Int) { (self.folder, self.maxFileSize, self.maxFiles) = (folder, maxFileSize, max(maxFiles, 1)) }

    func append(_ event: DiagnosticEvent) {
        queue.async { [self] in
            do {
                try write(event)
                failureLogged.withLock { $0 = false }
            } catch {
                guard !failureLogged.withLock({ logged in defer { logged = true }; return logged }) else { return }
                Diagnostics.logger(.app).error("the journal could not be written: \(error.localizedDescription)")
            }
        }
    }

    private func write(_ event: DiagnosticEvent) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        let line = try encoder.encode(event) + Data("\n".utf8), files = FileManager.default, url = file(0)
        if let size = (try? files.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 0, size + line.count > maxFileSize {
            try? files.removeItem(at: file(maxFiles - 1))
            for index in stride(from: maxFiles - 2, through: 0, by: -1) { try? files.moveItem(at: file(index), to: file(index + 1)) }
        }
        if !files.fileExists(atPath: url.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            guard files.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    private func file(_ index: Int) -> URL { folder.appendingPathComponent(index == 0 ? "journal.jsonl" : "journal.\(index).jsonl") }
}

extension DiagnosticEvent {
    /// The kinds the app creates: those of the Add menu, and songs, added from the library.
    static let knownKinds = Set(PlanEditing.newKinds.map(\.kind) + [.song])

    /// A slide gone live. A service file written by hand or by another app can put words in an item's id or kind, so the id is kept only
    /// when it is a UUID and the kind only when the app creates it, else `other`.
    init(live item: PlanItem, slide: Int) {
        let kind = Self.knownKinds.contains(item.kind) ? item.kind.rawValue : "other"
        self.init(name: "live", kind: kind, item: UUID(uuidString: item.id) == nil ? nil : item.id, slide: slide)
    }
}

extension AppCommand {
    /// The command's case name without its values, which can hold titles, words or paths.
    var diagnosticName: String { Mirror(reflecting: self).children.first?.label ?? String(describing: self) }
}
