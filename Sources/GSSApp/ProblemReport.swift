import AppKit

/// Help > Report a Problem (ADR 0014, section 4): a zip built on the Mac with system facts, the journal and this app's recent crash reports,
/// for the operator to send. Nothing here uses the network.
enum ProblemReport {
    /// Where macOS keeps the crash and hang reports of the account's apps.
    static let crashReports = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.appendingPathComponent("Logs/DiagnosticReports")

    /// The app, the system and the hardware, with nothing of the person or the Mac's name. Read on the main thread, for the displays.
    @MainActor static func systemFacts() -> String {
        let info = Bundle.main.infoDictionary, process = ProcessInfo.processInfo
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let displays = NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))@\(Int($0.backingScaleFactor))x" }
        return """
        App: \(info?["CFBundleShortVersionString"] as? String ?? "development") (\(info?["CFBundleVersion"] as? String ?? "-"))
        macOS: \(process.operatingSystemVersionString)
        Architecture: \(architecture)
        Model: \(String(cString: model))
        Processors: \(process.processorCount)
        Memory: \(process.physicalMemory / 1_073_741_824) GB
        Displays: \(displays.joined(separator: ", "))
        Language: \(Locale.preferredLanguages.first ?? "-")

        """
    }

    /// Builds `GlobalServiceStudio-Report-<UTC time>.zip` in `destination` and returns it: `facts` as `system.txt`, the journal's files, and
    /// the files of `crashReports` named after this app and changed in the 30 days before `now`. It blocks, so call it off the main thread;
    /// the journal is read on its own queue, between two events.
    static func build(facts: String, journal: DiagnosticJournal?, crashReports: URL?, into destination: URL, now: Date = Date()) throws -> URL {
        let files = FileManager.default, stamp = DateFormatter()
        (stamp.locale, stamp.timeZone, stamp.dateFormat) = (Locale(identifier: "en_US_POSIX"), TimeZone(identifier: "UTC"), "yyyyMMdd-HHmmss")
        let name = "GlobalServiceStudio-Report-\(stamp.string(from: now))", staging = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = staging.appendingPathComponent(name), zip = destination.appendingPathComponent(name + ".zip")
        defer { try? files.removeItem(at: staging) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(facts.utf8).write(to: folder.appendingPathComponent("system.txt"))
        let copy = { (source: URL, wanted: (URL) -> Bool) in
            for file in (try? files.contentsOfDirectory(at: source, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where wanted(file) {
                try files.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
            }
        }
        if let journal {
            try journal.queue.sync { try copy(journal.folder) { $0.lastPathComponent.hasPrefix("journal.") && $0.pathExtension == "jsonl" } }
        }
        if let crashReports {
            try copy(crashReports) { file in
                guard file.lastPathComponent.hasPrefix("GlobalServiceStudio"), let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
                return changed > now.addingTimeInterval(-30 * 86_400)
            }
        }
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        // Reading a folder "for uploading" makes the system zip it into a temporary file that lives until the block returns.
        var coordination: NSError?, result: Result<URL, any Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordination) { zipped in
            result = Result { try files.copyItem(at: zipped, to: zip); return zip }
        }
        if let coordination { throw coordination }
        return try result.get()
    }
}
