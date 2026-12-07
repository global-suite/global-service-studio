import AppKit
import GSSCore
import SwiftUI

extension AppState {
    /// Before Resume Service: chooses for each recorded output without a connected display the one the Output menu would choose to show it
    /// (`AudienceOutputController.toggleOutput`), so displays not remembered between launches do not keep the outputs off.
    func chooseResumeDisplays(screens: [ScreenInfo], operatorScreen: ScreenID?) {
        for role in resumeOffer?.outputs ?? [] {
            let chosen: [OutputRole: ScreenID?] = [.audience: outputScreen, .key: keyOutputScreen, .stage: stageOutputScreen]
            guard !screens.contains(where: { $0.id == chosen[role] ?? nil }),
                  let screen = defaultOutputScreen(screens: screens, operatorScreenID: operatorScreen, avoiding: chosen.filter { $0.key != role }.map(\.value)) else { continue }
            switch role {
            case .audience: perform(.selectOutputScreen(screen.id))
            case .key: perform(.selectKeyOutputScreen(screen.id))
            case .stage: perform(.selectStageOutputScreen(screen.id))
            }
        }
    }
}

/// The banner at the top of the operator window after an unclean exit (ADR 0013, section 1; design/resume-offer, B): it offers to resume the service
/// without blocking preparing, and after resuming lists what could not be restored until OK.
struct ResumeBanner: View {
    @ObservedObject var state: AppState
    let appearance: Appearance
    @State private var showsDetails = false
    var body: some View {
        if state.isResuming {
            banner("arrow.counterclockwise", Appearance.accent, "Resuming the service…", nil) { ProgressView().controlSize(.small) } details: {}
        } else if let position = state.resumeOffer {
            banner("arrow.counterclockwise", Appearance.accent, "Global Service Studio closed unexpectedly.", "Resume the service where it stopped? Nothing is on air.") {
                Button { showsDetails.toggle() } label: { Label(Strings.text("Details"), systemImage: showsDetails ? "chevron.down" : "chevron.right") }.buttonStyle(.borderless)
                Button(Strings.text("Dismiss")) { state.perform(.dismissResume) }
                Button(Strings.text("Resume Service")) { NSApp.sendAction(#selector(MainWindowController.resumeService(_:)), to: nil, from: nil) }.buttonStyle(.borderedProminent)
            } details: { if showsDetails { details(position) } }
        } else if let problems = state.resumeProblems, !problems.isEmpty {
            banner("exclamationmark.triangle", Appearance.label, "The service was resumed, but some things could not be restored.", nil) {
                Button(Strings.text("OK")) { state.perform(.dismissResume) }.buttonStyle(.borderedProminent)
            } details: { ForEach(problems.indices, id: \.self) { Label(Self.message(problems[$0]), systemImage: "exclamationmark.triangle") } }
        }
    }

    private func banner<Buttons: View, Details: View>(_ symbol: String, _ tint: RGBA, _ title: String, _ message: String?,
                                                       @ViewBuilder buttons: () -> Buttons, @ViewBuilder details: () -> Details) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 18)).foregroundColor(tint.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Strings.text(title)).font(.system(size: 13, weight: .semibold))
                    if let message { Text(Strings.text(message)) }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer()
                buttons()
            }
            details().padding(.leading, 30)
        }
        .padding(EdgeInsets(top: 10, leading: 20, bottom: 12, trailing: 16)).frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.contentRaised.color).overlay(alignment: .leading) { Appearance.accent.color.frame(width: 3) }
        .overlay(alignment: .bottom) { appearance.separator.color.frame(height: 1) }
    }

    /// What resuming brings back, from the recorded position.
    private func details(_ position: LivePosition) -> some View {
        let none = Strings.text("None"), outputs = position.outputs.map { Self.outputName($0) }, background: String
        switch position.background {
        case .none: background = none
        case .color(let hex): background = hex
        case .image(let path), .video(let path): background = OnScreenLine.name(of: URL(fileURLWithPath: path))
        }
        let columns: [(String, String)] = [("Slide", position.slide.map { String(format: Strings.text("Slide %ld"), $0 + 1) } ?? none), ("Background", background),
            ("Video", position.video.map { String(format: Strings.text("%1$@, comes back paused at %2$@"), OnScreenLine.name(of: URL(fileURLWithPath: $0.path)), VideoTransport.time($0.seconds)) } ?? none),
            ("Outputs", outputs.isEmpty ? none : outputs.formatted(.list(type: .and).locale(Locale(identifier: Strings.language))))]
        return HStack(alignment: .top, spacing: 16) {
            ForEach(columns, id: \.0) { title, value in
                VStack(alignment: .leading, spacing: 6) { Text(Strings.text(title)).font(.system(size: 11, weight: .medium)).foregroundColor(Appearance.labelSecondary.color); Text(value) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private static func outputName(_ role: OutputRole) -> String {
        switch role {
        case .audience: return Strings.text("Audience Output")
        case .key: return Strings.text("Key Output")
        case .stage: return Strings.text("Stage Output")
        }
    }

    /// What the operator is told about a thing a resume could not restore.
    private static func message(_ problem: ResumeProblem) -> String {
        switch problem {
        case .serviceFile: return Strings.text("The service file could not be found or read, so nothing is on air.")
        case .item: return Strings.text("The item that was live is no longer in the service, so it stays off air.")
        case .slide: return Strings.text("The slide that was live no longer exists, so it stays off air.")
        case .background(let path): return String(format: Strings.text("The background “%@” could not be found or shown, so no background is on air."), OnScreenLine.name(of: URL(fileURLWithPath: path)))
        case .video(let path): return String(format: Strings.text("The video “%@” could not be found or played, so it stays off air."), OnScreenLine.name(of: URL(fileURLWithPath: path)))
        case .output(let role): return String(format: Strings.text("%@ is not shown: no display is chosen for it."), outputName(role))
        }
    }
}
