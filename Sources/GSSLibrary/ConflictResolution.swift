import CryptoKit
import Foundation
import GSSCore

/// How the operator resolves a conflict (ADR 0013, section 2): keep the version on disk, or with the file gone discard theirs; keep theirs over
/// it, or with the file gone restore it; or keep both as separate items.
public enum ConflictChoice: String, Sendable {
    case keepDisk, keepMine, keepBoth
}

extension Library {
    /// The conflict copies the app wrote (`SaveConflict`) still among the songs, plans and presentations, newest first by modification date, each
    /// with the file it was written beside, named as the copy without ` (conflict …)`, which may be gone. A folder or copy that cannot be read is left out.
    func conflictCopies() -> [SaveConflict] {
        var found: [(conflict: SaveConflict, modified: Date)] = []
        for (kind, folder) in [("song", songsFolder), ("plan", plansFolder), ("presentation", presentationsFolder)] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !name.hasPrefix(".") {
                let copy = SaveCheck.key(folder.appendingPathComponent(name))
                guard let range = name.range(of: #" \(conflict \d{4}-\d{2}-\d{2} \d{6}( \d+)?\)\.\#(kind)\.json$"#, options: .regularExpression),
                      let id = try? Self.id(in: Data(contentsOf: copy), kind: kind) else { continue }
                let file = copy.deletingLastPathComponent().appendingPathComponent(name[..<range.lowerBound] + ".\(kind).json")
                found.append((SaveConflict(file: file, copy: copy, id: id), (try? copy.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast))
            }
        }
        return found.sorted { $0.modified > $1.modified }.map(\.conflict)
    }

    /// The conflict of each item, by its newest copy (`conflictCopies()`).
    public func conflicts() -> [SaveConflict] {
        var seen = Set<UUID>()
        return conflictCopies().filter { seen.insert($0.id).inserted }
    }

    /// Resolves `conflict` and returns whether its file still holds the item. Every copy of the item goes to the Trash through `trash`, never
    /// deleted, or, when that fails, to a folder of this library in `discarded`; the version kept is `conflict.copy`. `keepDisk` keeps only the
    /// file. `keepMine` writes the copy's bytes beside the file, swaps them atomically with it, recorded in `checking`, then trashes the file;
    /// a file holding another item stays, and they go beside it. `keepBoth` saves the copy's item as a new item, with an `id` derived from the copy,
    /// so a retry finds it instead of adding another, and the title `title` gives; the file stays.
    public func resolve(_ conflict: SaveConflict, _ choice: ConflictChoice, title: (String) -> String, checking: SaveCheck, trash: (URL) throws -> Void,
                        discarded: URL?) throws -> Bool {
        let files = FileManager.default, data = try Data(contentsOf: conflict.copy), file = conflict.file
        let onDisk = (try? Self.id(in: Data(contentsOf: file), kind: conflict.kind)) == conflict.id
        func discard(_ url: URL) throws {
            do { try trash(url) } catch {
                guard let folder = discarded?.appendingPathComponent(id.uuidString.lowercased()) else { throw error }
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                try files.moveItem(at: url, to: folder.appendingPathComponent("\(UUID().uuidString.prefix(8)) \(url.lastPathComponent)"))
            }
        }
        switch choice {
        case .keepDisk: break
        case .keepMine:
            let target = onDisk || !files.fileExists(atPath: file.path) ? file
                : file.deletingPathExtension().deletingPathExtension().appendingPathExtension("\(conflict.id.uuidString.prefix(8).lowercased()).\(conflict.kind).json")
            let temp = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).resolving")
            let backup = target.deletingLastPathComponent().appendingPathComponent("\(target.deletingPathExtension().lastPathComponent) (replaced).json")
            try data.write(to: temp, options: .atomic)
            do {
                // A file at the path, the item's or the operator's version from an earlier attempt, is swapped atomically, never leaving it empty.
                if files.fileExists(atPath: backup.path) { try discard(backup) }
                if files.fileExists(atPath: target.path) {
                    _ = try files.replaceItemAt(target, withItemAt: temp, backupItemName: backup.lastPathComponent, options: .withoutDeletingBackupItem)
                } else { try files.moveItem(at: temp, to: target) }
            } catch { try? files.removeItem(at: temp); throw error }
            checking.record(try checking.read(from: target), of: target, id: conflict.id)
            if files.fileExists(atPath: backup.path) { try discard(backup) }
        case .keepBoth:
            let newID = Array(SHA256.hash(data: Data((conflict.copy.lastPathComponent + conflict.id.uuidString).utf8))).withUnsafeBufferPointer { NSUUID(uuidBytes: $0.baseAddress) as UUID }
            switch conflict.kind {
            case "song": var song = try Song.decode(from: data); (song.id, song.title) = (newID, title(song.title)); try save(song)
            case "plan": var plan = try Plan.decode(from: data); (plan.id, plan.title) = (newID, title(plan.title)); try save(plan)
            default: var deck = try Presentation.decode(from: data); (deck.id, deck.title) = (newID, title(deck.title)); try save(deck)
            }
        }
        // The copy kept goes last, so a retry after a failure here still has it.
        for copy in conflictCopies() where copy.id == conflict.id && copy.copy != conflict.copy { try discard(copy.copy) }
        try discard(conflict.copy)
        return onDisk
    }

    private static func id(in data: Data, kind: String) throws -> UUID {
        switch kind {
        case "song": try Song.decode(from: data).id
        case "plan": try Plan.decode(from: data).id
        default: try Presentation.decode(from: data).id
        }
    }
}
