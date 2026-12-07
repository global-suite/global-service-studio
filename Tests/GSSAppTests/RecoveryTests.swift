import AVFoundation
import Combine
import Foundation
import GSSCore
import GSSLibrary
import os
import XCTest
@testable import GSSApp

/// ADR 0013, section 1: the live position record and the unclean-exit marker. Every text here is invented.
@MainActor final class RecoveryTests: XCTestCase {
    private let hymn = Song(title: "Invented Hymn", language: "en", sections: (1...3).map { (number: Int) in
        SongSection(id: "v\(number)", kind: .verse, number: number, lines: [SongLine(text: ["en": "Invented line \(number)"])])
    })
    private let id = UUID().uuidString.lowercased()

    private func temporaryFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RecoveryTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// A state in `TestHome` recording in `folder`, once the previous run is read (positions are not recorded before), with a plan of one song of three slides open.
    private func state(_ folder: URL) -> (AppState, Recovery) {
        _ = TestHome.folder
        let recovery = Recovery(folder: folder), state = AppState(settings: nil, recovery: recovery)
        recovery.queue.sync {}
        settle(state)
        state.perform(.openPlan(Plan(title: "Invented Service", items: [PlanItem(id: id, kind: .song, title: "Invented Hymn", song: hymn.id)]), songs: [hymn]))
        return (state, recovery)
    }

    /// The position on disk once every write asked for so far is done.
    private func written(_ recovery: Recovery) throws -> LivePosition {
        recovery.queue.sync {}
        return try JSONDecoder().decode(LivePosition.self, from: Data(contentsOf: XCTUnwrap(recovery.positionFile)))
    }

    private func previousRun(_ recovery: Recovery) -> PreviousRun {
        let read = expectation(description: "previous run"), result = OSAllocatedUnfairLock<PreviousRun>(initialState: (false, nil))
        recovery.previousRun { previous in result.withLock { $0 = previous }; read.fulfill() }
        wait(for: [read], timeout: 10)
        return result.withLock { $0 }
    }

    private func waitFor<Value: Equatable>(_ published: Published<Value>.Publisher, _ value: Value) {
        let shown = expectation(description: "published")
        let subscription = published.first { $0 == value }.sink { _ in shown.fulfill() }
        wait(for: [shown], timeout: 10)
        subscription.cancel()
    }

    func testAGoLiveRecordsTheItemSlideAndOutputsAndAClearRecordsCleared() throws {
        let (state, recovery) = state(temporaryFolder())
        [AppCommand.selectOutputScreen(7), .showAudienceOutput(true), .goToSlide(1)].forEach(state.perform)
        var position = try written(recovery)
        XCTAssertEqual([position.item, position.slide.map(String.init)], [id, "1"])
        XCTAssertEqual(position.plan, state.program.plan.id)
        XCTAssertEqual(position.outputs, [.audience])
        XCTAssertFalse(position.cleared)
        XCTAssertNil(position.serviceFile)
        state.perform(.clearSlide)
        position = try written(recovery)
        XCTAssertTrue(position.cleared)
        XCTAssertEqual(position.slide, 1, "a clear keeps the slide it cleared")
    }

    func testABackgroundIsRecordedWithItsPath() throws {
        let (state, recovery) = state(temporaryFolder())
        state.perform(.setBackground(.color("#112233")))
        waitFor(state.$background, .color("#112233"))
        XCTAssertEqual(try written(recovery).background, .color("#112233"))
        let image = try png()
        state.perform(.setBackground(.image(image)))
        waitFor(state.$background, .image(image))
        XCTAssertEqual(try written(recovery).background, .image(path: image.path), "recorded where it is published, after the decode")
        state.perform(.clearAll)
        XCTAssertEqual(try written(recovery).background, LivePosition.Media.none)
    }

    func testAFullScreenVideoIsRecordedWithWhetherItIsPausedAndItsPosition() throws {
        let (state, recovery) = state(temporaryFolder()), film = try blackClip(in: .temporaryDirectory)
        state.perform(.playFullScreen(film))
        waitFor(state.$fullScreenVideo, film)
        var video = try XCTUnwrap(written(recovery).video, "recorded where it is published")
        XCTAssertEqual([video.path, String(video.paused)], [film.path, "false"])
        XCTAssertEqual(video.seconds, 0, accuracy: 0.5)
        [AppCommand.toggleVideoPause, .setVideoPosition(2)].forEach(state.perform)
        video = try XCTUnwrap(written(recovery).video)
        XCTAssertEqual([video.path, String(video.paused)], [film.path, "true"])
        XCTAssertEqual(video.seconds, 2, accuracy: 0.01)
        state.perform(.stopVideo)
        XCTAssertNil(try written(recovery).video)
    }

    func testAPlayingFullScreenVideoRecordsItsPositionEveryTwoSeconds() throws {
        let (state, recovery) = state(temporaryFolder()), film = try blackClip(in: .temporaryDirectory)
        state.perform(.playFullScreen(film))
        waitFor(state.$fullScreenVideo, film)
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        XCTAssertGreaterThan(try XCTUnwrap(written(recovery).video).seconds, 1, "recorded while it plays, without a command")
        state.perform(.stopVideo)
    }

    /// B1: the record follows the service file, set after the plan when a service opens and alone when a new service is saved.
    func testOpeningOrSavingAServiceRecordsItsFile() throws {
        _ = TestHome.folder
        let recovery = Recovery(folder: temporaryFolder()), state = AppState(recovery: recovery), folder = temporaryFolder()
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let library = try Library.open(folder)
        let a = Plan(title: "Invented A", items: [PlanItem(id: "a1", kind: .item, title: "A")]), b = Plan(title: "Invented B", items: [PlanItem(id: "b1", kind: .item, title: "B")])
        let (fileA, fileB) = (try library.save(a), try library.save(b))
        [AppCommand.openService(fileA), .openService(fileB)].forEach { state.perform($0); settle(state) }
        var position = try written(recovery)
        XCTAssertEqual([position.plan.uuidString, position.serviceFile], [b.id.uuidString, fileB.path])
        [AppCommand.newService, .saveService].forEach { state.perform($0); settle(state) }
        position = try written(recovery)
        XCTAssertEqual(position.serviceFile, try XCTUnwrap(state.serviceFile).path)
    }

    func testAnEqualPositionIsNotWrittenAgain() throws {
        let (state, recovery) = state(temporaryFolder())
        state.perform(.goToSlide(1))
        let file = try XCTUnwrap(recovery.positionFile)
        _ = try written(recovery)
        try Data("unchanged".utf8).write(to: file)
        [AppCommand.goToSlide(1), .setMode(.live), .selectPart(1)].forEach(state.perform)
        recovery.queue.sync {}
        XCTAssertEqual(try Data(contentsOf: file), Data("unchanged".utf8), "nothing on air changed, so nothing was written")
        state.perform(.goToSlide(2))
        XCTAssertEqual(try written(recovery).slide, 2)
    }

    func testABurstOfGoLivesEndsWithTheLatestOnDiskWithoutWaitingForWrites() throws {
        let (state, recovery) = state(temporaryFolder()), file = try XCTUnwrap(recovery.positionFile)
        recovery.queue.sync {}
        let opened = try Data(contentsOf: file)
        recovery.queue.suspend()
        [AppCommand.goToSlide(0), .nextSlide, .nextSlide, .previousSlide, .goToSlide(2)].forEach(state.perform)
        XCTAssertEqual(try Data(contentsOf: file), opened, "nothing is written on the main thread")
        recovery.queue.resume()
        XCTAssertEqual(try written(recovery).slide, 2)
    }

    func testTheMarkerTellsAnUncleanExitWithTheLastPositionAndACleanQuitClearsIt() throws {
        let folder = temporaryFolder()
        let first = Recovery(folder: folder)
        XCTAssertTrue(previousRun(first) == (false, nil), "a first launch is clean")
        let (state, recovery) = state(folder)
        state.perform(.goToSlide(2))
        let position = try written(recovery)

        let diagnostics = Diagnostics(folder: temporaryFolder()), crashed = Recovery(folder: folder)
        _ = AppState(settings: nil, diagnostics: diagnostics, recovery: crashed)
        XCTAssertTrue(previousRun(crashed) == (true, position), "a launch after a run that did not quit is unclean, with where it was")
        try XCTUnwrap(diagnostics.journal).queue.sync {}
        let journal = try String(contentsOf: XCTUnwrap(diagnostics.journal).folder.appendingPathComponent("journal.jsonl"), encoding: .utf8)
        XCTAssertTrue(journal.contains("\"name\":\"uncleanExit\""), journal)
        XCTAssertFalse(journal.contains(folder.path), "no path in the journal")

        let quit = expectation(description: "quit")
        crashed.quit { quit.fulfill() }
        wait(for: [quit], timeout: 10)
        XCTAssertFalse(previousRun(Recovery(folder: folder)).uncleanExit, "a launch after a normal quit is clean")
    }

    func testAStoreWithoutAFolderWritesNothing() throws {
        _ = TestHome.folder
        let folder = try XCTUnwrap(Recovery.defaultFolder)
        XCTAssertTrue(folder.path.hasPrefix(TestHome.folder.path), "tests never touch the operator's folder")
        let state = AppState()
        [AppCommand.goToSlide(0), .clearSlide, .setBackground(.color("#112233"))].forEach(state.perform)
        state.recovery.queue.sync {}
        XCTAssertNil(state.recovery.positionFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testAFailedWriteNeverReachesTheAppAndLaterPositionsAreWrittenOnceTheyCanBe() throws {
        let folder = temporaryFolder()
        try Data().write(to: folder)
        let (state, recovery) = state(folder)
        state.perform(.goToSlide(1))
        recovery.queue.sync {}
        XCTAssertEqual(state.programIndex, 1, "the command ran")
        XCTAssertTrue(recovery.failureLogged.withLock { $0 }, "the failure is logged")
        XCTAssertEqual(try Data(contentsOf: folder), Data())
        try FileManager.default.removeItem(at: folder)
        state.perform(.setMode(.live))
        XCTAssertEqual(try written(recovery).slide, 1, "the same position is written again once it can be")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(recovery.markerFile).path), "and the marker with it")
        XCTAssertFalse(recovery.failureLogged.withLock { $0 }, "a write that succeeds ends the run of failures")
        state.perform(.goToSlide(2))
        XCTAssertEqual(try written(recovery).slide, 2)
    }

    /// A 4 × 2 PNG made with Core Graphics.
    private func png() throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let url = temporaryFolder().appendingPathExtension("png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
}

extension XCTestCase {
    /// A 64 × 36 H.264 clip of five seconds of black frames, in `folder`.
    @MainActor func blackClip(in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).mp4"), writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 36])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 36,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<120 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            XCTAssertTrue(adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 24)))
        }
        input.markAsFinished()
        let finished = expectation(description: "clip written")
        writer.finishWriting { finished.fulfill() }
        wait(for: [finished], timeout: 10)
        return url
    }
}
