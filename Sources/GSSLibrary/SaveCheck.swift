import CryptoKit
import Foundation

/// A save that found its file changed on disk, gone, or never read, so it left `file` as it was and wrote the app's version to `copy` beside it
/// (ADR 0013, section 2). The copy keeps the kind's extension, so the library lists it as another file with the same `id` (ADR 0007, rule 6).
/// `Library.conflicts()` lists the copies still in the library the same way, until a resolution moves them to the Trash.
public struct SaveConflict: Error, Equatable, Sendable {
    public let file, copy: URL
    /// The item's `id`.
    public let id: UUID
    /// `song`, `plan` or `presentation`, from the file name.
    public var kind: String { copy.deletingPathExtension().pathExtension }
}

/// The bytes of a library file as read, with the number of saves run before the read (`SaveCheck.read(from:)`).
public struct FileRead: Sendable {
    public let data: Data
    let saves: Int
}

/// The SHA-256 of each library file the app read or wrote, by file, and the file of each item, by `id`, so a save never overwrites a file changed
/// elsewhere (ADR 0013, section 2). It has no lock: the app uses it only on the serial queue that does its file work.
public final class SaveCheck: @unchecked Sendable {
    private var hashes: [URL: Data] = [:], files: [UUID: URL] = [:]
    /// The conflict copy of each file whose save found a conflict, rewritten by its later saves until the file is read again.
    private var copies: [URL: URL] = [:]
    /// How many saves ran, and the count after the last save of each file, so a read older than a save of its file never replaces its record.
    private var saves = 0, saved: [URL: Int] = [:]
    /// What a file whose save found a conflict is recorded as: no SHA-256 is empty, so every later save goes to a copy until it is read again.
    private static let conflicted = Data()

    public init() {}

    /// The bytes of a library file, read now, for `record`.
    public func read(from file: URL) throws -> FileRead { FileRead(data: try Data(contentsOf: file), saves: saves) }

    /// Records the bytes of item `id` read from `file`, the version the app opened, so a save of it that was in conflict writes over it again;
    /// nothing when the file was saved after the read, whose record is newer.
    public func record(_ read: FileRead, of file: URL, id: UUID) {
        guard saved[Self.key(file), default: 0] <= read.saves else { return }
        (hashes[Self.key(file)], files[id], copies[Self.key(file)]) = (Self.hash(read.data), Self.key(file), nil)
    }

    /// `record`, only when no file is recorded for item `id`, so the file a read or save chose for it stays its file.
    public func recordUnknown(_ read: FileRead, of file: URL, id: UUID) { if files[id] == nil { record(read, of: file, id: id) } }

    /// The files recorded for an item, which a rescan checks again.
    public var recordedFiles: [URL] { Array(files.values) }

    /// What a change FSEvents reported in `file` is (ADR 0007, rule 4): nil when it holds the bytes last read or written there, the app's own
    /// write; else its bytes now, nil when it is gone or unreadable, and the `id` of the item last read from or written to it, if any.
    public func change(of file: URL) -> (read: FileRead?, id: UUID?)? {
        let key = Self.key(file), read = try? read(from: key)
        if let read, hashes[key] == Self.hash(read.data) { return nil }
        return (read, files.first { $0.value == key }?.key)
    }

    /// Writes item `id` atomically to its file, the one it was last read from or written to in `target`'s folder (over `target`, which can be a
    /// conflict copy holding its `id`), else `target`, and returns it. The file must hold the bytes last read or written there, or, never read, be
    /// missing; otherwise it is left untouched, `data` goes atomically to its conflict copy, a new one beside it unless a save since its last
    /// read made one, and `SaveConflict` is thrown.
    func write(_ data: Data, to target: URL, id: UUID) throws -> URL {
        let key = Self.key(target), folder = key.deletingLastPathComponent()
        let file = files[id].flatMap { $0.deletingLastPathComponent() == folder ? $0 : nil } ?? key
        let onDisk = FileManager.default.fileExists(atPath: file.path) ? Self.hash(try Data(contentsOf: file)) : nil
        (saves, saved[file]) = (saves + 1, saves + 1)
        guard onDisk == hashes[file] else {
            let copy = copies[file].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? Self.conflictCopy(of: file)
            (hashes[file], copies[file]) = (Self.conflicted, copy)
            try data.write(to: copy, options: .atomic)
            throw SaveConflict(file: file, copy: copy, id: id)
        }
        try data.write(to: file, options: .atomic)
        (hashes[file], files[id]) = (Self.hash(data), file)
        return file == key ? target : file
    }

    private static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    /// A file by its folder with symbolic links resolved, as a folder listing names it, and its name, which may be gone.
    static func key(_ file: URL) -> URL { file.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(file.lastPathComponent) }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        (formatter.calendar, formatter.locale, formatter.dateFormat) = (Calendar(identifier: .gregorian), Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd HHmmss")
        return formatter
    }()

    /// `<name> (conflict <yyyy-MM-dd HHmmss>).<kind>.json` beside `file`, with ` 2`, ` 3` and so on after the time while that name is taken.
    private static func conflictCopy(of file: URL) -> URL {
        let kind = ".\(file.deletingPathExtension().pathExtension).\(file.pathExtension)", name = file.deletingPathExtension().deletingPathExtension().lastPathComponent
        let time = stamp.string(from: Date()), folder = file.deletingLastPathComponent()
        return (1...).lazy.map { folder.appendingPathComponent("\(name) (conflict \(time)\($0 == 1 ? "" : " \($0)"))\(kind)") }
            .first { !FileManager.default.fileExists(atPath: $0.path) }!
    }
}

extension Library {
    /// The one write of songs, plans and presentations, atomic and through `checking` when given; returns the file written.
    func write(_ data: Data, to url: URL, id: UUID, checking: SaveCheck?) throws -> URL {
        if let checking { return try checking.write(data, to: url, id: id) }
        try data.write(to: url, options: .atomic)
        return url
    }
}
