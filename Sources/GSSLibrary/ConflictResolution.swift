import Foundation
import GSSCore

/// How the operator resolves a conflict (ADR 0013, section 2): keep the version on disk, or with the file gone discard theirs; keep theirs over
/// it, or with the file gone restore it; or keep both as separate items.
public enum ConflictChoice: String, Sendable {
    case keepDisk, keepMine, keepBoth
}

extension Library {
    /// The conflict copies the app wrote (`SaveConflict`) still among the songs, plans and presentations: for each item `id`, its newest copy by
    /// name, with the file it was written beside, named as the copy without ` (conflict …)`, which may be gone. A copy that cannot be read is left out.
    public func conflicts() throws -> [SaveConflict] {
        let kinds: [(String, URL, (Data) throws -> UUID)] = [("song", songsFolder, { try Song.decode(from: $0).id }),
                                                             ("plan", plansFolder, { try Plan.decode(from: $0).id }),
                                                             ("presentation", presentationsFolder, { try Presentation.decode(from: $0).id })]
        var found: [UUID: SaveConflict] = [:]
        for (kind, folder, read) in kinds {
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(by: >) where !name.hasPrefix(".") {
                let copy = SaveCheck.key(folder.appendingPathComponent(name))
                guard let range = name.range(of: #" \(conflict \d{4}-\d{2}-\d{2} \d{6}( \d+)?\)\.\#(kind)\.json$"#, options: .regularExpression),
                      let id = try? read(Data(contentsOf: copy)), found[id] == nil else { continue }
                found[id] = SaveConflict(file: copy.deletingLastPathComponent().appendingPathComponent(name[..<range.lowerBound] + ".\(kind).json"), copy: copy, id: id)
            }
        }
        return found.values.sorted { $0.copy.path < $1.copy.path }
    }

    /// Resolves `conflict` and returns whether its file was on disk; what is discarded or replaced goes to the Trash through `trash`, never deleted.
    /// `keepDisk` trashes the copy. `keepMine` trashes the file, if any, writes the copy's bytes in its place through `checking`, so the next
    /// checked save writes over them, then trashes the copy. `keepBoth` saves the copy's item as a new item, with a new `id` and the title `title`
    /// gives, then trashes the copy; the file stays as it is.
    public func resolve(_ conflict: SaveConflict, _ choice: ConflictChoice, title: (String) -> String, checking: SaveCheck,
                        trash: (URL) throws -> Void) throws -> Bool {
        let onDisk = FileManager.default.fileExists(atPath: conflict.file.path), data = try Data(contentsOf: conflict.copy)
        switch choice {
        case .keepDisk: break
        case .keepMine:
            if onDisk { try trash(conflict.file) }
            checking.cleared(conflict.file, id: conflict.id)
            _ = try write(data, to: conflict.file, id: conflict.id, checking: checking)
        case .keepBoth:
            switch conflict.kind {
            case "song": var song = try Song.decode(from: data); (song.id, song.title) = (UUID(), title(song.title)); try save(song, checking: checking)
            case "plan": var plan = try Plan.decode(from: data); (plan.id, plan.title) = (UUID(), title(plan.title)); try save(plan, checking: checking)
            default: var deck = try Presentation.decode(from: data); (deck.id, deck.title) = (UUID(), title(deck.title)); try save(deck, checking: checking)
            }
        }
        try trash(conflict.copy)
        return onDisk
    }
}
