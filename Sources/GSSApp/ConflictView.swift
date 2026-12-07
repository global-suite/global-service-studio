import GSSCore
import GSSLibrary
import SwiftUI

/// The kind of item a conflict copy holds: the one mapping of `SaveConflict.kind` in the app, as `Library.resolve` maps it (anything but a song
/// or a plan is a presentation).
enum ConflictKind {
    case song, plan, presentation
    init(_ conflict: SaveConflict) { self = conflict.kind == "song" ? .song : conflict.kind == "plan" ? .plan : .presentation }

    /// The kind journaled, and the English title of the alert and the conflict view.
    var journal: String { self == .plan ? "service" : self == .song ? "song" : "presentation" }
    var title: String {
        switch self {
        case .song: "The song was changed outside the app."
        case .plan: "The service was changed outside the app."
        case .presentation: "The presentation was changed outside the app."
        }
    }
}

extension PresentationImageScaling {
    /// The scalings the app offers, with the English key of each label, in the order of the Scaling control.
    static let titled: [(title: String, scaling: PresentationImageScaling)] = [("Fit", .fit), ("Fill", .fill), ("Stretch", .stretch)]
}

/// Both versions of an item in conflict (ADR 0013, section 2), read on `fileQueue`: the one in its file and the operator's, in the conflict copy.
public struct ConflictVersions: Equatable, Sendable {
    public enum Version: Equatable, Sendable {
        case song(Song), plan(Plan), presentation(Presentation)

        /// The item's id and title.
        var header: (id: UUID, title: String) {
            switch self {
            case .song(let song): (song.id, song.title)
            case .plan(let plan): (plan.id, plan.title)
            case .presentation(let deck): (deck.id, deck.title)
            }
        }
    }

    /// What reading one side found: its version, no file holding the item (gone, as `Library.resolve` sees it), or a file that could not be
    /// read or decoded.
    public enum Side: Equatable, Sendable {
        case version(Version), gone, failed
        var version: Version? { if case .version(let version) = self { version } else { nil } }
    }

    public let conflict: SaveConflict
    public let disk, mine: Side
    /// Whether a side could not be read; `loadConflicts` reads both again.
    var failed: Bool { disk == .failed || mine.version == nil }

    init(_ conflict: SaveConflict) { (self.conflict, disk, mine) = (conflict, Self.read(conflict.file, conflict), Self.read(conflict.copy, conflict)) }

    /// The item of `conflict` in `file`: gone when no file holds it, failed when the file cannot be read or decoded.
    private static func read(_ file: URL, _ conflict: SaveConflict) -> Side {
        guard FileManager.default.fileExists(atPath: file.path) else { return .gone }
        guard let version = try? version(ConflictKind(conflict), Data(contentsOf: file)) else { return .failed }
        return version.header.id == conflict.id ? .version(version) : .gone
    }

    /// An item of `kind` decoded from a library file's bytes.
    static func version(_ kind: ConflictKind, _ data: Data) throws -> Version {
        switch kind {
        case .song: try .song(Song.decode(from: data))
        case .plan: try .plan(Plan.decode(from: data))
        case .presentation: try .presentation(Presentation.decode(from: data))
        }
    }
}

/// A part of a version the conflict view compares by `key`: the title, a song's order, a section with its lines, a service's date and items, or a
/// presentation's slides.
struct ConflictBlock: Equatable {
    let key, name: String
    let lines: [String]

    /// The blocks of a version; `program` names the songs and presentations of a service's items.
    static func blocks(of version: ConflictVersions.Version, program: Program) -> [ConflictBlock] {
        let title = ConflictBlock(key: "title", name: Strings.text("Title"), lines: [version.header.title])
        switch version {
        case .song(let song):
            let order = SongPart.parts(of: song, mode: .separateSlides).map(\.name).joined(separator: " · ")
            return [title, ConflictBlock(key: "order", name: Strings.text("Order"), lines: [order])]
                + song.sections.map { ConflictBlock(key: "s" + $0.id, name: Strings.sectionName($0), lines: $0.lines.map { $0.text[song.language] ?? "" }) }
        case .plan(let plan):
            let date = [ServiceDate.display(plan.date) ?? plan.date, plan.times?.first?.start].compactMap { $0 }
            let items = plan.items.map { $0.title ?? $0.song.flatMap { program.songs[$0]?.title } ?? $0.presentation.flatMap { program.presentations[$0]?.title } ?? "" }
            return [title, ConflictBlock(key: "date", name: Strings.text("Date"), lines: date), ConflictBlock(key: "items", name: Strings.text("Items"), lines: items)]
        case .presentation(let deck):
            let slides = deck.slides.enumerated().map { number, slide in
                let image = slide.elements.first { $0.kind == .image }
                let scaling = image.flatMap { image in PresentationImageScaling.titled.first { $0.scaling == image.effectiveScaling } }.map { Strings.text($0.title) }
                return [String(number + 1), slide.label, image?.media.map { ($0.path as NSString).lastPathComponent }, scaling]
                    .compactMap { $0 }.joined(separator: " · ")
            }
            return [title, ConflictBlock(key: "slides", name: Strings.text("Slides"), lines: slides)]
        }
    }
}

extension AppState {
    /// The item in conflict whose compare view Prepare shows instead of its editor: the song or presentation of the plan item edited, else the
    /// service, which the run sheet and the item editor edit; in the song builder, the prepared song. Nil when that item is not in conflict.
    func conflictInPrepare(runSheet: Bool) -> UUID? {
        let item = selectedPlanItem.flatMap { program.plan.items.indices.contains($0) ? program.plan.items[$0] : nil }
        let shown: [UUID?] = runSheet ? [program.plan.id] : item.map { [$0.song, $0.presentation, program.plan.id] } ?? [song.id]
        return shown.compactMap { $0 }.first { conflicts[$0] != nil }
    }
}

/// The mark of an item in conflict in the sidebar: an icon and the word, never color alone.
struct ConflictMark: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "doc.on.doc").foregroundColor(Appearance.accent.color)
            Text(Strings.text("Conflict")).foregroundColor(Appearance.label.color)
        }
        .font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
    }
}

/// The conflict view (design B of `design/save-conflict/`): it replaces the editor of an item in conflict with the version on disk and the
/// operator's side by side, differences marked in place and identical parts collapsed, and each choice under the version it keeps.
struct ConflictView: View {
    @ObservedObject var state: AppState
    let appearance: Appearance
    let id: UUID
    /// Whether the question before Keep My Version replaces the file on disk is shown.
    @State private var confirmsReplace = false

    private var conflict: SaveConflict? { state.conflicts[id] }

    var body: some View {
        let versions = state.conflictVersions.flatMap { $0.conflict == conflict ? $0 : nil }, title = versions?.mine.version?.header.title ?? ""
        VStack(alignment: .leading, spacing: 12) {
            Text(conflict.map { Strings.text(ConflictKind($0).title) } ?? "")
                .font(.system(size: 15, weight: .semibold)).foregroundColor(Appearance.label.color)
            Label(Strings.text("Saving is paused for this item until you choose a version."), systemImage: "pause.circle")
            if state.waitsForOffAir(id) { Label(Strings.text("Resolve this conflict after the service is off air."), systemImage: "exclamationmark.circle") }
            if let versions { compare(versions) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel(Strings.text("Reading both versions…")) }
            Divider()
            choices(versions, title: title).disabled(versions == nil)
        }
        .font(.system(size: 13)).foregroundColor(Appearance.labelSecondary.color)
        .padding(EdgeInsets(top: 18, leading: 24, bottom: 16, trailing: 24))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(appearance.window.color)
        .task(id: conflict) { state.perform(.compareConflict(id)) }
        .alert(Strings.text("Replace the version on disk?"), isPresented: $confirmsReplace) {
            Button(Strings.text("Replace"), role: .destructive) { state.perform(.resolveConflict(id, .keepMine)) }
            Button(Strings.text("Cancel"), role: .cancel) {}
        } message: {
            Text(String(format: Strings.text("The version on disk goes to the Trash, and “%@” becomes your version. Computers that sync this library get your version too."), title))
        }
    }

    /// One row per block: a block the same on both sides collapses into one row that opens both. With the file gone, or a side that could not be
    /// read, that side says so and the other shows whole.
    private func compare(_ versions: ConflictVersions) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    ForEach([("On disk", "externaldrive"), ("Your version", "pencil")], id: \.0) {
                        Label(Strings.text($0.0), systemImage: $0.1).fontWeight(.semibold).foregroundColor(Appearance.label.color).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let disk = versions.disk.version, let mine = versions.mine.version {
                    let (left, right) = (ConflictBlock.blocks(of: disk, program: state.program), ConflictBlock.blocks(of: mine, program: state.program))
                    ForEach(left.map(\.key) + right.map(\.key).filter { key in !left.contains { $0.key == key } }, id: \.self) { key in
                        row(left.first { $0.key == key }, right.first { $0.key == key })
                    }
                } else {
                    HStack(alignment: .top, spacing: 16) { column(versions.disk, title: versions.mine.version?.header.title ?? ""); column(versions.mine, title: "") }
                }
            }
        }
    }

    /// One side shown alone: its whole version, the file gone, or a version that could not be read.
    @ViewBuilder private func column(_ read: ConflictVersions.Side, title: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch read {
            case .version(let version): ForEach(ConflictBlock.blocks(of: version, program: state.program), id: \.key) { side($0, other: nil, compared: false) }
            case .gone:
                Label(Strings.text("No file on disk"), systemImage: "xmark.circle").fontWeight(.semibold).foregroundColor(Appearance.label.color)
                Text(String(format: Strings.text("The file of “%@” is no longer in the library folder."), title)).fixedSize(horizontal: false, vertical: true)
            case .failed: Label(Strings.text("This version could not be read."), systemImage: "exclamationmark.triangle").foregroundColor(Appearance.label.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ left: ConflictBlock?, _ right: ConflictBlock?) -> some View {
        if let left, left == right {
            DisclosureGroup {
                HStack(alignment: .top, spacing: 16) { lines(left) { _ in false }; lines(left) { _ in false } }
            } label: {
                HStack(spacing: 8) { Text(left.name).fontWeight(.semibold).foregroundColor(Appearance.label.color); Text(Strings.text("Same in both")) }
            }
        } else {
            HStack(alignment: .top, spacing: 16) { side(left, other: right); side(right, other: left) }
        }
    }

    /// A block under its name. `compared` with `other`, the block of the other side: "Changed" with each differing line marked, or "Not in this
    /// version" when this side has none.
    private func side(_ block: ConflictBlock?, other: ConflictBlock?, compared: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text((block ?? other)?.name ?? "").fontWeight(.semibold).foregroundColor(Appearance.label.color)
                if compared { Text(Strings.text(block == nil ? "Not in this version" : "Changed")) }
            }
            if let block {
                lines(block) { index in compared && (other.map { !$0.lines.indices.contains(index) || $0.lines[index] != block.lines[index] } ?? true) }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(appearance.contentRaised.color))
    }

    /// The lines of a block, each one `isChanged` says differs in bold and underlined, never marked by color alone.
    private func lines(_ block: ConflictBlock, isChanged: @escaping (Int) -> Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(block.lines.indices, id: \.self) { index in
                let changed = isChanged(index)
                Text(block.lines[index]).fontWeight(changed ? .semibold : .regular).underline(changed, color: Appearance.accent.color).foregroundColor(Appearance.label.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The choices, each under the version it keeps; Keep Both, or with the file gone Restore My Version, is the default button (Return). Those
    /// that would reopen or replace the service on air wait until it is off air (`waitsForOffAir`), and those that need a side that could not
    /// be read are disabled.
    private func choices(_ versions: ConflictVersions?, title: String) -> some View {
        let waits = state.waitsForOffAir(id), noMine = versions?.mine.version == nil
        return HStack(alignment: .top, spacing: 16) {
            if versions?.disk == .gone {
                choice("Discard My Version", "trash", Strings.text("Goes to the Trash."), disabled: waits) { state.perform(.resolveConflict(id, .keepDisk)) }
                choice("Restore My Version", "arrow.counterclockwise", Strings.text("Writes it back to the library folder."), primary: true, disabled: noMine) {
                    state.perform(.resolveConflict(id, .keepMine))
                }
            } else {
                choice("Keep Version on Disk", "externaldrive", Strings.text("Your edits go to the Trash."), disabled: waits || versions?.disk == .failed) {
                    state.perform(.resolveConflict(id, .keepDisk))
                }
                choice("Keep Both", "rectangle.split.2x1", String(format: Strings.text("Your version becomes a separate item, “%@”."), String(format: Strings.text("%@ (copy)"), title)),
                       primary: true, disabled: waits || noMine) { state.perform(.resolveConflict(id, .keepBoth)) }
                choice("Keep My Version…", "pencil", Strings.text("Replaces the one on disk, after you confirm."), disabled: noMine) { confirmsReplace = true }
            }
        }
    }

    private func choice(_ title: String, _ icon: String, _ note: String, primary: Bool = false, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        VStack(spacing: 6) {
            Button(action: action) { Label(Strings.text(title), systemImage: icon) }.controlSize(.large).keyboardShortcut(primary ? .defaultAction : nil).disabled(disabled)
            Text(note).font(.system(size: 11)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}
