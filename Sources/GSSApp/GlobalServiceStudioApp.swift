import AppKit
import GSSLibrary

/// Starts the application.
public enum GlobalServiceStudioApp {
    /// Runs the app until it quits.
    @MainActor public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings()
    private let diagnostics = Diagnostics(folder: Diagnostics.defaultFolder)
    private let recovery = Recovery(folder: Recovery.defaultFolder)
    private lazy var state = AppState(settings: settings, indexURL: LibraryIndex.defaultURL, diagnostics: diagnostics, recovery: recovery,
                                             discarded: Recovery.discardedFolder, autosaveDelay: 1.5, drafts: Recovery.draftsFolder, watchesLibrary: true)
    private lazy var settingsWindow = SettingsWindowController(state: state, settings: settings)
    private lazy var windowController = MainWindowController(state: state)
    private lazy var audienceOutput = AudienceOutputController(state: state, operatorWindow: windowController.window)
    private lazy var keyOutput = AudienceOutputController(state: state, role: .key, operatorWindow: windowController.window)
    private lazy var stageOutput = AudienceOutputController(state: state, role: .stage, operatorWindow: windowController.window)
    private lazy var backgroundMenu = BackgroundMenuController(state: state)
    private lazy var serviceMenus = ServiceMenus(state: state)
    /// The developer measurement, only when launched with `--measure-live` (docs/live-measurement.md).
    private var measurement: LiveMeasurement?

    func applicationDidFinishLaunching(_ notification: Notification) {
        diagnostics.record(DiagnosticEvent(name: "launched"), .app)
        diagnostics.watchdog.setActivity("launch")
        diagnostics.watchdog.start()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = MainMenu.make(output: OutputMenu.make(audience: audienceOutput.menu, key: keyOutput.menu, stage: stageOutput.menu, background: backgroundMenu.menu), services: serviceMenus)
        windowController.showWindow(nil)
        state.perform(.openLaunchService)
        state.perform(.openMostRecentSong)
        state.perform(.openLibraryIndex)
        NSApp.activate(ignoringOtherApps: true)
        measurement = LiveMeasurement.startIfRequested(state: state, operatorWindow: windowController.window)
        // The measurement runs its own watchdog, so only one pings the main thread.
        if measurement != nil { diagnostics.watchdog.stop() }
    }

    @objc func showSettings(_ sender: Any?) { settingsWindow.show() }

    /// Help > Report a Problem: builds the report in Downloads off the main thread and shows it in Finder; nothing is sent (ADR 0014).
    @objc func reportProblem(_ sender: Any?) {
        let facts = ProblemReport.systemFacts(), diagnostics = diagnostics
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        DispatchQueue.global(qos: .utility).async {
            let report = Result { try ProblemReport.build(facts: facts, journal: diagnostics.journal, crashReports: ProblemReport.crashReports, into: downloads) }
            Task { @MainActor in
                switch report {
                case .success(let zip): NSWorkspace.shared.activateFileViewerSelecting([zip])
                case .failure(let error):
                    diagnostics.failed("The problem report could not be created.", error, .app)
                    let alert = NSAlert()
                    (alert.messageText, alert.informativeText) = (Strings.text("The problem report could not be created."), error.localizedDescription)
                    alert.runModal()
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Autosaves at once and asks to save unsaved changes to the service before quitting, then waits for every write already asked for, so none is lost:
    /// `.terminateLater` leaves the main thread free to apply their results, and only a failed write keeps the app open, with its alert.
    /// A quit that goes ahead removes the unclean-exit marker first (ADR 0013, section 1).
    /// A save that found its file changed outside the app is not a failed write: the operator's version is on disk in the conflict copy, so the
    /// quit goes ahead, once its alert, shown modally while quitting, is read (ADR 0013, section 2).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        windowController.showsAlertsModally = true
        guard windowController.mayReplaceService(quitting: true) else { windowController.showsAlertsModally = false; return .terminateCancel }
        state.finishWrites { [recovery, windowController, state] finished in
            guard finished else {
                windowController.showsAlertsModally = false
                // The app stays open: autosave goes on, and a Don't Save answered for quitting no longer applies.
                state.resumeAutosave()
                return NSApp.reply(toApplicationShouldTerminate: false)
            }
            recovery.quit { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }
}
