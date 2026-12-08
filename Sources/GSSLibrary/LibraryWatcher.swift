import CoreServices
import Foundation

/// What FSEvents reported in a watched library folder (ADR 0007, rule 2): the files that changed, or that events were dropped, a subfolder must
/// be scanned again or the folder itself moved, so the whole library must be scanned again.
public enum LibraryChange: Equatable, Sendable {
    case files([URL])
    case rescan
}

/// Watches a library folder with FSEvents, its events coalesced over `latency` seconds and reported to `handler` on its own serial queue,
/// never the main thread, until `stop()` or release.
public final class LibraryWatcher: @unchecked Sendable {
    public let folder: URL
    private var stream: FSEventStreamRef?
    private static let queue = DispatchQueue(label: "GSS library watching")
    private final class Handler: Sendable { let report: @Sendable (LibraryChange) -> Void; init(_ report: @escaping @Sendable (LibraryChange) -> Void) { self.report = report } }

    public init?(folder: URL, latency: TimeInterval = 0.3, handler: @escaping @Sendable (LibraryChange) -> Void) {
        guard let stream = Self.stream(folder, latency, Handler(handler), Self.queue) else { return nil }
        (self.folder, self.stream) = (folder, stream)
    }

    /// Events were dropped, a subfolder must be scanned again, or the folder itself moved.
    private static let rescans = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                                                         | kFSEventStreamEventFlagRootChanged)

    /// What a batch of events with these flags reports about these paths.
    static func change(flags: [FSEventStreamEventFlags], paths: [String]) -> LibraryChange {
        flags.contains { $0 & rescans != 0 } ? .rescan : .files(paths.map { URL(fileURLWithPath: $0) })
    }

    /// Reports a batch of events to the stream's handler.
    private static let report: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        let handler = Unmanaged<Handler>.fromOpaque(info!).takeUnretainedValue()
        handler.report(change(flags: Array(UnsafeBufferPointer(start: flags, count: count)), paths: unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []))
    }

    /// A started stream, which owns the handler and releases it with itself, so a callback already queued never outlives what it calls.
    private static func stream(_ folder: URL, _ latency: TimeInterval, _ handler: Handler, _ queue: DispatchQueue) -> FSEventStreamRef? {
        let info = Unmanaged.passRetained(handler)
        var context = FSEventStreamContext(version: 0, info: info.toOpaque(), retain: nil,
                                           release: { Unmanaged<Handler>.fromOpaque($0!).release() }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes
        guard let stream = FSEventStreamCreate(nil, report, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags)) else {
            info.release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        if FSEventStreamStart(stream) { return stream }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        return nil
    }

    deinit { stop() }

    /// Stops watching.
    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
