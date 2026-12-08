import Foundation
import GSSCore
import os

/// Where the service is on air, recorded so a crash can resume it (ADR 0013, section 1). Plain values, since GSSCore's plans are not Codable.
/// It stays on the Mac and may hold paths (section 6); it is not the diagnostics journal, which never does.
struct LivePosition: Codable, Equatable, Sendable {
    /// What the media layer shows, as `Background`, by path.
    enum Media: Codable, Equatable, Sendable { case none, color(String), image(path: String), video(path: String) }
    /// The full-screen video, whether it is paused and its position in seconds.
    struct Video: Codable, Equatable, Sendable { var path: String, paused: Bool, seconds: Double }

    var plan: UUID
    /// The path of the service file; nil for a service never saved.
    var serviceFile: String?
    /// The live plan item's `id` and the slide within the item; nil when nothing is on air.
    var item: String?, slide: Int?
    var cleared: Bool
    var background: Media
    var video: Video?
    /// The outputs shown.
    var outputs: [OutputRole]
}

extension LivePosition.Media {
    init(_ background: Background) {
        switch background {
        case .none: self = .none
        case .color(let hex): self = .color(hex)
        case .image(let url): self = .image(path: url.path)
        case .video(let url): self = .video(path: url.path)
        }
    }
}

extension LivePosition {
    /// Whether nothing was on air: no slide, background, video or output, so there is nothing to resume.
    var restoresNothing: Bool { item == nil && background == .none && video == nil && outputs.isEmpty }
}

extension LivePosition.Media {
    /// The path of an image or video.
    var file: String? {
        switch self {
        case .image(let path), .video(let path): return path
        case .none, .color: return nil
        }
    }
}

extension Background {
    /// The background a recorded media layer showed.
    init(_ media: LivePosition.Media) {
        switch media {
        case .none: self = .none
        case .color(let hex): self = .color(hex)
        case .image(let path): self = .image(URL(fileURLWithPath: path))
        case .video(let path): self = .video(URL(fileURLWithPath: path))
        }
    }
}

/// What a resume could not restore and left off air (ADR 0013, section 1), with the recorded path of a missing background or video.
enum ResumeProblem: Equatable, Sendable { case serviceFile, item, slide, background(String), video(String), output(OutputRole) }

/// The previous run, read at launch: whether it ended without a normal quit, and the last position it recorded.
typealias PreviousRun = (uncleanExit: Bool, lastPosition: LivePosition?)

/// Keeps the live position in `position.json` and marks a run in progress with `running`, in its folder, on its own serial queue, never the
/// main thread or `fileQueue` (ADR 0013, section 1). Writes are atomic and coalesced: positions handed over faster than they are written leave
/// only the latest to write. A write that fails is logged once until a write succeeds, like the journal's; the app never sees it, and the next
/// position handed over, even an equal one, is written again, with the marker if it is not written yet.
/// A store without a folder records nothing.
public final class Recovery: Sendable {
    /// `~/Library/Application Support/GlobalServiceStudio/Recovery`, outside the library folder, so no sync tool copies it.
    static let defaultFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("GlobalServiceStudio/Recovery")
    /// `~/Library/Application Support/GlobalServiceStudio/Discarded`: where a resolved conflict's discarded file goes on a volume without a
    /// Trash, outside the library folder, so no sync tool copies it.
    static let discardedFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("GlobalServiceStudio/Discarded")

    /// `~/Library/Application Support/GlobalServiceStudio/Recovery/Drafts`: where autosave keeps a song that does not validate (ADR 0013, section 2).
    static let draftsFolder = defaultFolder?.appendingPathComponent("Drafts")

    let folder: URL?
    let queue = DispatchQueue(label: "GSS recovery", qos: .utility)
    /// Whether the current run of failed writes was logged; internal so the tests can read it.
    let failureLogged = OSAllocatedUnfairLock(initialState: false)
    /// The last position handed over, and the one waiting for the queue, nil once taken.
    private let positions = OSAllocatedUnfairLock(initialState: (last: LivePosition?.none, waiting: LivePosition?.none))
    private let previous = OSAllocatedUnfairLock<PreviousRun>(initialState: (false, nil))
    /// Whether this run's marker is written; only the queue uses it.
    private let marked = OSAllocatedUnfairLock(initialState: false)

    var positionFile: URL? { folder?.appendingPathComponent("position.json") }
    var markerFile: URL? { folder?.appendingPathComponent("running") }

    /// Reads, on the queue, what the last run left before this run writes anything, then marks this run in progress.
    public init(folder: URL?) {
        self.folder = folder
        guard let positionFile, let markerFile else { return }
        queue.async { [self] in
            let unclean = FileManager.default.fileExists(atPath: markerFile.path)
            let last = try? JSONDecoder().decode(LivePosition.self, from: Data(contentsOf: positionFile))
            previous.withLock { $0 = (unclean, last) }
            _ = mark()
        }
    }

    /// Calls `done` on the queue with the previous run, once it is read.
    func previousRun(_ done: @escaping @Sendable (PreviousRun) -> Void) {
        queue.async { [self] in done(previous.withLock { $0 }) }
    }

    /// Hands a position over to be written, unless it equals the last one; it never waits for a write.
    func record(_ position: LivePosition) {
        guard let positionFile else { return }
        let schedule = positions.withLock { positions -> Bool in
            guard positions.last != position else { return false }
            defer { positions = (position, position) }
            return positions.waiting == nil
        }
        guard schedule else { return }
        queue.async { [self] in
            let waiting = positions.withLock { positions in defer { positions.waiting = nil }; return positions.waiting }
            guard let waiting, let data = try? JSONEncoder().encode(waiting) else { return }
            if !(mark() && write(data, to: positionFile)) { positions.withLock { $0.last = nil } }
        }
    }

    /// Writes this run's marker unless it is written already; whether it is written.
    private func mark() -> Bool {
        guard let markerFile, !marked.withLock({ $0 }) else { return true }
        let written = write(Data(), to: markerFile)
        marked.withLock { $0 = written }
        return written
    }

    /// A normal quit: once the positions handed over are written, removes the marker, then calls `done` on the main thread.
    func quit(_ done: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            if let markerFile { try? FileManager.default.removeItem(at: markerFile) }
            DispatchQueue.main.async { done() }
        }
    }

    private func write(_ data: Data, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            failureLogged.withLock { $0 = false }
            return true
        } catch {
            guard !failureLogged.withLock({ logged in defer { logged = true }; return logged }) else { return false }
            Diagnostics.logger(.app).error("the recovery record could not be written: \(error.localizedDescription)")
            return false
        }
    }
}
