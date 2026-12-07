import GSSCore
import GSSLibrary
import SwiftUI

/// Both versions of an item in conflict (ADR 0013, section 2), read on `fileQueue`: the one in its file, nil when the file is gone or holds
/// another item, and the operator's, in the conflict copy.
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

    public let conflict: SaveConflict
    public let disk: Version?, mine: Version

    init(_ conflict: SaveConflict) throws {
        mine = try Self.version(conflict.kind, Data(contentsOf: conflict.copy))
        let disk = try? Self.version(conflict.kind, Data(contentsOf: conflict.file))
        (self.conflict, self.disk) = (conflict, disk?.header.id == conflict.id ? disk : nil)
    }

    /// An item of `kind` (`song`, `plan` or `presentation`) decoded from a library file's bytes.
    static func version(_ kind: String, _ data: Data) throws -> Version {
        switch kind {
        case "song": try .song(Song.decode(from: data))
        case "plan": try .plan(Plan.decode(from: data))
        default: try .presentation(Presentation.decode(from: data))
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
                return [String(number + 1), slide.label, image?.media.map { ($0.path as NSString).lastPathComponent }, image.map { Strings.text($0.effectiveScaling.rawValue.capitalized) }]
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
        let versions = state.conflictVersions.flatMap { $0.conflict == conflict ? $0 : nil }, title = versions?.mine.header.title ?? ""
        VStack(alignment: .leading, spacing: 12) {
            Text(Strings.text(conflict?.kind == "plan" ? "The service was changed outside the app."
                              : conflict?.kind == "presentation" ? "The presentation was changed outside the app." : "The song was changed outside the app."))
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

    /// One row per block: a block the same on both sides collapses into one row that opens both; with the file gone, the left side says so and
    /// the operator's version shows whole.
    private func compare(_ versions: ConflictVersions) -> some View {
        let mine = ConflictBlock.blocks(of: versions.mine, program: state.program), disk = versions.disk.map { ConflictBlock.blocks(of: $0, program: state.program) }
        let keys = (disk ?? []).map(\.key) + mine.map(\.key).filter { key in !(disk ?? []).contains { $0.key == key } }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    ForEach([("On disk", "externaldrive"), ("Your version", "pencil")], id: \.0) {
                        Label(Strings.text($0.0), systemImage: $0.1).fontWeight(.semibold).foregroundColor(Appearance.label.color).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let disk {
                    ForEach(keys, id: \.self) { key in row(disk.first { $0.key == key }, mine.first { $0.key == key }) }
                } else {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(Strings.text("No file on disk"), systemImage: "xmark.circle").fontWeight(.semibold).foregroundColor(Appearance.label.color)
                            Text(String(format: Strings.text("The file of “%@” is no longer in the library folder."), versions.mine.header.title)).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 10) { ForEach(mine, id: \.key) { side($0, other: $0) } }
                    }
                }
            }
        }
    }

    @ViewBuilder private func row(_ left: ConflictBlock?, _ right: ConflictBlock?) -> some View {
        if let left, left == right {
            DisclosureGroup {
                HStack(alignment: .top, spacing: 16) { lines(left, other: left); lines(left, other: left) }
            } label: {
                HStack(spacing: 8) { Text(left.name).fontWeight(.semibold).foregroundColor(Appearance.label.color); Text(Strings.text("Same in both")) }
            }
        } else {
            HStack(alignment: .top, spacing: 16) { side(left, other: right); side(right, other: left) }
        }
    }

    /// A block under its name, and "Changed" when it differs from `other`, or "Not in this version" when this side has none.
    private func side(_ block: ConflictBlock?, other: ConflictBlock?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text((block ?? other)?.name ?? "").fontWeight(.semibold).foregroundColor(Appearance.label.color)
                if block != other { Text(Strings.text(block == nil ? "Not in this version" : "Changed")) }
            }
            if let block { lines(block, other: other) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(appearance.contentRaised.color))
    }

    /// The lines of a block, each one `other` does not have at its place in bold and underlined, never marked by color alone.
    private func lines(_ block: ConflictBlock, other: ConflictBlock?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(block.lines.indices, id: \.self) { index in
                let changed = other.map { !$0.lines.indices.contains(index) || $0.lines[index] != block.lines[index] } ?? true
                Text(block.lines[index]).fontWeight(changed ? .semibold : .regular).underline(changed, color: Appearance.accent.color).foregroundColor(Appearance.label.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The choices, each under the version it keeps; Keep Both, or with the file gone Restore My Version, is the default button (Return). Those
    /// that would reopen or replace the service on air wait until it is off air (`waitsForOffAir`).
    private func choices(_ versions: ConflictVersions?, title: String) -> some View {
        let waits = state.waitsForOffAir(id)
        return HStack(alignment: .top, spacing: 16) {
            if versions != nil, versions?.disk == nil {
                choice("Discard My Version", "trash", Strings.text("Goes to the Trash."), disabled: waits) { state.perform(.resolveConflict(id, .keepDisk)) }
                choice("Restore My Version", "arrow.counterclockwise", Strings.text("Writes it back to the library folder."), primary: true) { state.perform(.resolveConflict(id, .keepMine)) }
            } else {
                choice("Keep Version on Disk", "externaldrive", Strings.text("Your edits go to the Trash."), disabled: waits) { state.perform(.resolveConflict(id, .keepDisk)) }
                choice("Keep Both", "rectangle.split.2x1", String(format: Strings.text("Your version becomes a separate item, “%@”."), String(format: Strings.text("%@ (copy)"), title)),
                       primary: true, disabled: waits) { state.perform(.resolveConflict(id, .keepBoth)) }
                choice("Keep My Version…", "pencil", Strings.text("Replaces the one on disk, after you confirm.")) { confirmsReplace = true }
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
