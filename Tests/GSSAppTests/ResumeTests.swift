import Combine
import Foundation
import GSSCore
import GSSLibrary
import XCTest
@testable import GSSApp

/// ADR 0013, section 1: the resume offer after an unclean exit (design/resume-offer, B). Every text here is invented.
@MainActor final class ResumeTests: XCTestCase {
    private let hymn = Song(title: "Invented Hymn", language: "en", sections: (1...3).map { (number: Int) in
        SongSection(id: "v\(number)", kind: .verse, number: number, lines: [SongLine(text: ["en": "Invented line \(number)"])])
    })
    private lazy var plan = Plan(title: "Invented Service", date: "2026-11-29", items: [PlanItem(id: "welcome", kind: .item, title: "Invented Welcome"),
                                                                                        PlanItem(id: "hymn", kind: .song, title: "Invented Hymn", song: hymn.id)])

    /// A library in a new temporary folder holding the hymn and the service, and the service's file.
    private func service() throws -> (folder: URL, file: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ResumeTests-\(UUID().uuidString)"), library = try Library.open(folder)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        _ = try library.save(hymn)
        return (folder, try library.save(plan))
    }

    private func position(_ file: URL?, item: String? = "hymn", slide: Int? = 1, cleared: Bool = false, background: LivePosition.Media = .none,
                          video: LivePosition.Video? = nil, outputs: [OutputRole] = []) -> LivePosition {
        LivePosition(plan: plan.id, serviceFile: file?.path, item: item, slide: slide, cleared: cleared, background: background, video: video, outputs: outputs)
    }

    /// A launch, as the app does it, on the library in `folder` after a run that left `position` and, when `unclean`, its marker; `acting` runs before
    /// the previous run is read.
    private func launch(_ folder: URL, after position: LivePosition?, unclean: Bool = true, acting: AppCommand? = nil) throws -> AppState {
        let records = folder.appendingPathComponent("Recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        if unclean { try Data().write(to: records.appendingPathComponent("running")) }
        if let position { try JSONEncoder().encode(position).write(to: records.appendingPathComponent("position.json")) }
        _ = TestHome.folder
        let state = AppState(diagnostics: Diagnostics(folder: records), recovery: Recovery(folder: records))
        if let acting { state.perform(acting) }
        [AppCommand.chooseLibraryFolder(folder), .openLaunchService].forEach(state.perform)
        state.recovery.queue.sync {}
        settle(state)
        return state
    }

    /// Resume Service, then waits until the restore is done.
    private func resume(_ state: AppState) {
        state.perform(.resumeService)
        let done = expectation(description: "resumed"), subscription = state.$resumeProblems.first { $0 != nil }.sink { _ in done.fulfill() }
        withExtendedLifetime(subscription) { wait(for: [done], timeout: 10) }
    }

    /// The position on disk once the writes asked for so far are done.
    private func recorded(_ state: AppState) throws -> LivePosition? {
        state.recovery.queue.sync {}
        return try? JSONDecoder().decode(LivePosition.self, from: Data(contentsOf: XCTUnwrap(state.recovery.positionFile)))
    }

    private func journal(_ state: AppState) throws -> String {
        let journal = try XCTUnwrap(state.diagnostics.journal)
        journal.queue.sync {}
        return try String(contentsOf: journal.folder.appendingPathComponent("journal.jsonl"), encoding: .utf8)
    }

    /// The live item and slide within it, whether cleared, the background, whether the audience output shows and whether a full-screen video is on.
    private func onAir(_ state: AppState) -> [String] {
        [state.liveItem.map { "\($0)/\(state.programIndex - state.program.range(of: $0).lowerBound)" } ?? "nothing", "\(state.isCleared)", "\(state.background)",
         "\(state.isAudienceOutputShown)", "\(state.fullScreenVideo != nil)"]
    }

    func testTheOfferShowsOnlyAfterAnUncleanExitWithAPositionAndDismissingItChangesNothing() throws {
        let (folder, file) = try service(), recorded = position(file, background: .color("#112233"), outputs: [.audience])
        XCTAssertNil(try launch(folder, after: recorded, unclean: false).resumeOffer, "a clean exit")
        XCTAssertNil(try launch(folder, after: nil).resumeOffer, "no position recorded")
        let state = try launch(folder, after: recorded), program = state.program
        XCTAssertEqual(state.resumeOffer, recorded)
        XCTAssertEqual(onAir(state), ["nothing", "false", "none", "false", "false"], "nothing goes on air before the operator chooses")
        [AppCommand.selectOutputScreen(7), .dismissResume, .resumeService].forEach(state.perform)
        settle(state)
        XCTAssertEqual([state.resumeOffer == nil, state.resumeProblems == nil, state.program == program], [true, true, true], "offered once")
        XCTAssertEqual(onAir(state), ["nothing", "false", "none", "false", "false"])
    }

    func testResumeRestoresTheSlideBackgroundPausedVideoAndOutputsOnChosenDisplays() throws {
        let (folder, file) = try service(), film = try blackClip(in: folder)
        let state = try launch(folder, after: position(file, slide: 0, background: .color("#112233"), video: .init(path: film.path, paused: false, seconds: 2), outputs: [.audience, .key]))
        state.perform(.selectOutputScreen(7))
        XCTAssertNotNil(state.resumeOffer, "choosing a display keeps the offer")
        resume(state)
        XCTAssertEqual(state.program.plan.id, plan.id, "the plan read from disk")
        XCTAssertEqual(onAir(state), ["1/0", "false", "color(\"#112233\")", "true", "true"])
        XCTAssertEqual(state.fullScreenVideo, film)
        XCTAssertTrue(state.isVideoPaused, "a full-screen video comes back paused")
        XCTAssertEqual(state.fullScreenPlayer?.player.rate, 0, "never playing on its own")
        XCTAssertEqual(state.videoClock.elapsed, 2, accuracy: 0.01)
        XCTAssertFalse(state.isKeyOutputShown)
        XCTAssertEqual(state.resumeProblems, [.output(.key)], "no display is chosen for the key output")
        XCTAssertNil(state.resumeOffer)
    }

    func testWhatNoLongerResolvesOnDiskStaysOffAirAndIsListed() throws {
        let (folder, file) = try service(), gone = folder.appendingPathComponent("Media/gone.png").path, lost = folder.appendingPathComponent("Media/lost.mp4").path
        var state = try launch(folder, after: position(file, item: "deleted", background: .image(path: gone), video: .init(path: lost, paused: true, seconds: 3)))
        resume(state)
        XCTAssertEqual(state.resumeProblems, [.background(gone), .video(lost), .item])
        XCTAssertEqual(onAir(state), ["nothing", "false", "none", "false", "false"])
        state = try launch(folder, after: position(file, slide: 9))
        resume(state)
        XCTAssertEqual(state.resumeProblems, [.slide], "a slide out of range")
        XCTAssertEqual(onAir(state), ["nothing", "false", "none", "false", "false"])
    }

    func testAMissingServiceFileIsListedAndNothingGoesOnAir() throws {
        let (folder, file) = try service()
        try FileManager.default.removeItem(at: file)
        for recorded in [position(file, background: .color("#112233")), position(nil)] {
            let state = try launch(folder, after: recorded), program = state.program
            resume(state)
            XCTAssertEqual(state.resumeProblems, [.serviceFile])
            XCTAssertEqual([state.program == program, state.alert == nil], [true, true], "told in the banner, not an alert")
            XCTAssertEqual(onAir(state), ["nothing", "false", "none", "false", "false"])
        }
    }

    func testPuttingSomethingOnAirOrOpeningAnotherServiceWithdrawsTheOfferAndRecordsAgain() throws {
        let (folder, file) = try service(), offered = position(file)
        for command in [AppCommand.nextSlide, .previousSlide, .goToSlide(0), .setBackground(.color("#112233")), .playFullScreen(file), .showAudienceOutput(true),
                        .showKeyOutput(true), .showStageOutput(true), .openService(file), .newService, .newServiceFromTemplate(file)] {
            let state = try launch(folder, after: offered)
            [AppCommand.selectOutputScreen(7), .setMode(.live), .clearSlide].forEach(state.perform)
            XCTAssertNotNil(state.resumeOffer, "nothing went on air yet")
            state.perform(command)
            XCTAssertNil(state.resumeOffer, "\(command)")
            XCTAssertNotEqual(try recorded(state), offered, "\(command)")
        }
    }

    func testACommandThatRunsBeforeTheOfferArrivesWithdrawsIt() throws {
        let (folder, file) = try service()
        XCTAssertNil(try launch(folder, after: position(file), acting: .goToSlide(0)).resumeOffer)
    }

    func testTheOfferedPositionStaysOnDiskUntilChosenAndAnEmptyOneIsNotOffered() throws {
        let (folder, file) = try service(), offered = position(file, outputs: [.audience]), state = try launch(folder, after: offered)
        [AppCommand.selectOutputScreen(7), .setMode(.live), .clearSlide].forEach(state.perform)
        XCTAssertEqual(try recorded(state), offered, "a second crash before choosing still offers it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(state.recovery.markerFile).path), "the run is marked")
        state.perform(.dismissResume)
        XCTAssertNil(try XCTUnwrap(recorded(state)).item, "recorded again once dismissed")
        XCTAssertNil(try launch(folder, after: position(file, item: nil, slide: nil)).resumeOffer, "nothing to restore")
    }

    func testAnotherPlanAtTheRecordedPathIsNotResumed() throws {
        let (folder, file) = try service()
        var other = position(file)
        other.plan = UUID()
        let state = try launch(folder, after: other), program = state.program
        resume(state)
        XCTAssertEqual(state.resumeProblems, [.serviceFile])
        XCTAssertEqual(state.program, program)
        XCTAssertEqual(onAir(state), ["nothing", "false", "none", "false", "false"])
    }

    func testResumeShowsEachOutputOnTheDisplayTheOutputMenuWouldChoose() throws {
        let (folder, file) = try service(), screens = [900_001, 900_002, 900_003].map { ScreenInfo(id: $0, name: "Invented Display") }
        var state = try launch(folder, after: position(file, outputs: [.audience, .key]))
        state.chooseResumeDisplays(screens: screens, operatorScreen: 900_001)
        resume(state)
        XCTAssertEqual([state.outputScreen, state.keyOutputScreen], [900_002, 900_003])
        XCTAssertEqual([state.isAudienceOutputShown, state.isKeyOutputShown, state.resumeProblems == []], [true, true, true])
        state = try launch(folder, after: position(file, outputs: [.audience]))
        state.chooseResumeDisplays(screens: Array(screens.prefix(1)), operatorScreen: 900_001)
        resume(state)
        XCTAssertEqual(state.resumeProblems, [.output(.audience)], "a single display")
    }

    /// Resume Service, then `command` once the service is read and while its media still prepares, then waits for what the restore would still do.
    private func resumeThenAct(_ state: AppState, _ command: AppCommand) {
        state.perform(.resumeService)
        let read = Date(timeIntervalSinceNow: 10)
        while state.isServiceLoading, Date() < read { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002)) }
        XCTAssertTrue(state.isResuming, "media still preparing")
        state.perform(command)
        XCTAssertFalse(state.isResuming, "\(command) stops the restore")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
    }

    func testAnOperatorsCommandWhileTheRestorePreparesItsMediaStopsItForGood() throws {
        let (folder, file) = try service(), film = try blackClip(in: folder)
        for command in [AppCommand.clearAll, .clearSlide, .setBackground(.color("#112233")), .stopVideo, .showAudienceOutput(false), .newService] {
            let state = try launch(folder, after: position(file, video: .init(path: film.path, paused: true, seconds: 1)))
            resumeThenAct(state, command)
            XCTAssertEqual([state.liveItem == nil, state.fullScreenVideo == nil, state.resumeProblems == nil], [true, true, true], "\(command) is not undone")
        }
        let state = try launch(folder, after: position(file, background: .video(path: film.path)))
        resumeThenAct(state, .goToSlide(0))
        XCTAssertEqual(state.background, .none, "the recorded background never applies after the operator took over; the slide has no cue")
    }

    func testResumeShowsItIsResumingAndJournalsTheOutcomeByKindOnly() throws {
        let (folder, file) = try service(), state = try launch(folder, after: position(file, outputs: [.key]))
        state.perform(.resumeService)
        XCTAssertTrue(state.isResuming)
        resume(state)
        XCTAssertFalse(state.isResuming)
        let journal = try journal(state)
        XCTAssertTrue(journal.contains(#""activity":"output=1","name":"resumed""#), journal)
        XCTAssertFalse(journal.contains(folder.lastPathComponent), "no path")
    }

    func testAnOperatorsSlideStopsTheRestoreSilentlyAndIsJournaled() throws {
        let (folder, file) = try service()
        for read in [false, true] {
            let state = try launch(folder, after: position(file, video: .init(path: try blackClip(in: folder).path, paused: true, seconds: 1)))
            state.perform(.resumeService)
            if read { settle(state) }
            state.perform(.goToSlide(0))
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            XCTAssertEqual(onAir(state), ["0/0", "false", "none", "false", "false"], "the restore stopped")
            XCTAssertEqual([state.resumeProblems == nil, state.isResuming], [true, false])
            XCTAssertTrue(try journal(state).contains(#""name":"resumeDropped""#))
        }
    }

    func testTheLaunchLoadNeverOverwritesAResumedServiceAndAClearedSlideIsRestoredCleared() throws {
        let (folder, file) = try service()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
        _ = try Library.open(folder).save(Plan(title: "Invented Later Service", date: "2026-12-01", items: []))
        let state = try launch(folder, after: position(file, slide: 2, cleared: true))
        state.perform(.openLaunchService)
        resume(state)
        settle(state)
        XCTAssertEqual(state.program.plan.id, plan.id)
        XCTAssertEqual(onAir(state), ["1/2", "true", "none", "false", "false"])
        XCTAssertEqual(state.resumeProblems, [])
    }
}
