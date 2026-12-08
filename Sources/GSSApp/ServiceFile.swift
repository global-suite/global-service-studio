import AppKit
import Combine
import GSSLibrary

/// The `YYYY-MM-DD` day of a service in the local time zone, and its display in the interface language.
enum ServiceDate {
    private static let posix: DateFormatter = {
        let formatter = DateFormatter()
        (formatter.calendar, formatter.locale, formatter.dateFormat) = (Calendar(identifier: .gregorian), Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd")
        return formatter
    }()
    static var today: String { string(from: Date()) }
    static func string(from date: Date) -> String { posix.string(from: date) }
    static func date(from text: String) -> Date? { posix.date(from: text) }
    /// The day in the medium date style of the interface language, such as "Nov 15, 2026"; nil without a valid date.
    static func display(_ text: String?, language: String = Strings.language) -> String? {
        text.flatMap(date(from:))?.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: language)))
    }
}

/// What to ask before the service is replaced by another or the app quits.
enum ServiceFile {
    enum Question: Equatable { case saveChanges, endAir }

    /// Unsaved changes ask Save, Don't Save or Cancel; something on air asks to confirm, except when quitting.
    static func questions(unsaved: Bool, onAir: Bool, quitting: Bool) -> [Question] {
        (unsaved ? [.saveChanges] : []) + (onAir && !quitting ? [.endAir] : [])
    }

    /// The dated services most recently changed, newest first; templates are left out.
    static func recent(_ listing: PlanListing, limit: Int = 5) -> [StoredPlan] {
        Array(listing.services.sorted { $0.modified > $1.modified }.prefix(limit))
    }
}

/// The New Service from Template submenu, listing the library's templates by title, and the Open Recent Service submenu, built from the plans
/// `AppState` lists off the main thread (ADR 0012, rule 3): each shows the list it has when it opens, asks for the plans on disk now, and fills in when
/// a newer list arrives.
@MainActor final class ServiceMenus: NSObject, NSMenuDelegate {
    let state: AppState, templates = NSMenu(), recent = NSMenu()
    private var subscription: AnyCancellable?

    init(state: AppState) {
        self.state = state
        super.init()
        subscription = state.$libraryPlans.sink { [weak self] listing in
            guard let self else { return }
            for menu in [self.templates, self.recent] { self.fill(menu, listing) }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu, state.libraryPlans)
        state.loadPlans()
    }

    private func fill(_ menu: NSMenu, _ listing: PlanListing?) {
        let isRecent = menu === recent
        let plans = isRecent ? listing.map { ServiceFile.recent($0) } ?? [] : listing?.templates ?? []
        menu.items = plans.map { stored in
            let date = ServiceDate.display(stored.plan.date)
            let title = isRecent ? String(format: Strings.text("%1$@ — %2$@"), stored.plan.title, date ?? "") : stored.plan.title
            let action = isRecent ? #selector(MainWindowController.openRecentService(_:)) : #selector(MainWindowController.newServiceFromTemplate(_:))
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.representedObject = stored.url
            return item
        }
        if menu.items.isEmpty { menu.items = [NSMenuItem(title: Strings.text("None"), action: nil, keyEquivalent: "")] }
    }
}

extension MainWindowController: NSOpenSavePanelDelegate {
    /// Asks the questions `ServiceFile.questions` gives, one alert at a time, with `ask`; false when the operator cancels or saving fails.
    /// Save waits for its write, so a failed save never lets the service it protected be replaced (S1c). Quitting autosaves first, without waiting,
    /// and asks nothing when the service's write was asked for: quitting waits for it with `finishWrites` (ADR 0013, section 2).
    func mayReplaceService(quitting: Bool = false, ask: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) -> Bool {
        let autosaved = quitting && state.autosave()
        // While the question is open, autosave never writes the service, so Don't Save is kept; Cancel lets it write the changes later.
        state.asksAboutService = true
        defer { state.asksAboutService = false }
        for question in ServiceFile.questions(unsaved: state.hasUnsavedServiceChanges && !autosaved, onAir: state.isOnAir, quitting: quitting) {
            let alert = NSAlert(), save = question == .saveChanges
            alert.messageText = Strings.text(save ? "Do you want to save the changes to this service?" : "This ends what is on air.")
            alert.informativeText = Strings.text(save ? "Your changes are lost if you don't save them." : "The words leave the screens and the background stays.")
            for title in save ? ["Save", "Don't Save", "Cancel"] : ["Continue", "Cancel"] { alert.addButton(withTitle: Strings.text(title)) }
            alert.buttons.last?.keyEquivalent = "\u{1b}"
            let answer = ask(alert)
            if answer == (save ? .alertThirdButtonReturn : .alertSecondButtonReturn) {
                state.resumeAutosave()
                return false
            }
            // Don't Save: the changes are never autosaved, even when the service stays open because another one could not be read.
            if save, answer == .alertSecondButtonReturn { state.discardsService = true }
            if save, answer == .alertFirstButtonReturn {
                state.saveService(waiting: true)
                if state.hasUnsavedServiceChanges { return false }
            }
        }
        // Quitting goes ahead: no autosave starts while it waits for the writes.
        if quitting { state.autosaveTimer?.invalidate() }
        return true
    }

    /// File > New Service.
    @objc func newService(_ sender: Any?) { if mayReplaceService() { state.perform(.newService) } }
    /// File > New Service from Template > a template.
    @objc func newServiceFromTemplate(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL, mayReplaceService() { state.perform(.newServiceFromTemplate(url)) }
    }
    /// File > Open Recent Service > a service: the same questions and opening as Open Service….
    @objc func openRecentService(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL, mayReplaceService() { state.perform(.openService(url)) }
    }
    /// The resume offer's Resume Service: the same questions as opening another service, then the resume (ADR 0013, section 1), with the outputs
    /// on the displays the Output menu would choose.
    @objc func resumeService(_ sender: Any?) {
        guard mayReplaceService() else { return }
        state.chooseResumeDisplays(screens: ScreenInfo.connected(), operatorScreen: window?.screen?.displayID)
        state.perform(.resumeService)
    }
    /// File > Save Service.
    @objc func saveService(_ sender: Any?) { state.perform(.saveService) }

    /// File > Open Service…: chooses a `.plan.json` file, starting in the library's Plans folder.
    @objc func openService(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        (panel.directoryURL, panel.delegate) = (state.libraryFolder.appendingPathComponent("Plans"), self)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self, self.mayReplaceService() else { return }
            self.state.perform(.openService(url))
        }
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool { url.hasDirectoryPath || url.lastPathComponent.hasSuffix(".plan.json") }

    /// File > Service Info…: edits the title, date and start time of the service.
    @objc func showServiceInfo(_ sender: Any?) {
        guard let window else { return }
        let alert = NSAlert(), title = NSTextField(string: state.program.plan.title), picker = NSDatePicker()
        (picker.datePickerStyle, picker.datePickerElements, picker.locale) = (.textFieldAndStepper, .yearMonthDay, Locale(identifier: Strings.language))
        picker.dateValue = state.program.plan.date.flatMap(ServiceDate.date(from:)) ?? Date()
        let start = NSTextField(string: state.program.plan.times?.first?.start ?? "")
        (start.placeholderString, start.toolTip) = (Strings.text("HH:MM"), Strings.text("The time the service starts, in 24-hour hours and minutes. Leave it empty for none."))
        title.widthAnchor.constraint(equalToConstant: 260).isActive = true
        start.widthAnchor.constraint(equalToConstant: 72).isActive = true
        let grid = NSGridView(views: [[NSTextField(labelWithString: Strings.text("Title")), title], [NSTextField(labelWithString: Strings.text("Date")), picker],
                                      [NSTextField(labelWithString: Strings.text("Start Time")), start]])
        grid.frame.size = grid.fittingSize
        (alert.messageText, alert.accessoryView) = (Strings.text("Service Info"), grid)
        for button in ["OK", "Cancel"] { alert.addButton(withTitle: Strings.text(button)) }
        alert.buttons[1].keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = title
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.state.perform(.setServiceInfo(title: title.stringValue, date: ServiceDate.string(from: picker.dateValue), start: start.stringValue))
        }
    }
}
