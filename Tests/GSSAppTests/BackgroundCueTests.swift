import AVFoundation
import CoreGraphics
import GSSCore
import GSSLibrary
import ImageIO
import XCTest
@testable import GSSApp

/// Song and part backgrounds go on air when the program reaches them (issue #122); every text here is invented.
@MainActor final class BackgroundCueTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GSSBackgroundCueTests-\(UUID().uuidString)")
    private let navy = ThemeBackground(kind: .color, color: "#0B1F3A")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func media(_ kind: ThemeBackgroundKind, _ path: String) -> ThemeBackground {
        ThemeBackground(kind: kind, media: MediaReference(path: path, sha256: String(repeating: "0", count: 64)))
    }

    private func song(_ title: String, _ backgrounds: SongBackgrounds?) -> Song {
        let lines = { (name: String) in (1...4).map { SongLine(text: ["en": "\(title) \(name) \($0)"]) } }
        var song = Song(title: title, language: "en", sections: [SongSection(id: "v1", kind: .verse, number: 1, lines: lines("verse")),
                                                                 SongSection(id: "c", kind: .chorus, lines: lines("chorus"))])
        song.backgrounds = backgrounds
        return song
    }

    /// A state whose library is the temporary folder, running Morning (verse, chorus, verse: slides 0-5), a plain item (6) and Evening (7-10).
    private func running(_ backgrounds: SongBackgrounds?, sequence: [String] = ["v1", "c", "v1"]) -> AppState {
        let state = AppState(), morning = song("Morning Invented", backgrounds), evening = song("Evening Invented", nil)
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        var item = PlanItem(id: "morning", kind: .song, song: morning.id)
        item.sequence = sequence
        let plan = Plan(title: "Invented", items: [item, PlanItem(id: "talk", kind: .item, title: "Talk"), PlanItem(id: "evening", kind: .song, song: evening.id)])
        state.perform(.openPlan(plan, songs: [morning, evening]))
        // The images of the first item are decoded ahead; waiting for that keeps it from racing a file the test writes next.
        settle(state)
        return state
    }

    /// A `width` × 2 PNG in the Media folder of a library, the test's by default, which is created first.
    private func png(_ name: String, width: Int = 4, library: URL? = nil) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 2))
        let library = library ?? folder, url = library.appendingPathComponent("Media/\(name)")
        _ = try Library.open(library)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// A short 64 × 36 H.264 clip in the library's Media folder.
    private func clip(_ name: String, frames: Int = 24) throws -> URL {
        let url = folder.appendingPathComponent("Media/\(name)")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 36])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 36,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<frames {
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

    private func waitFor<Value: Equatable>(_ value: Value, _ publisher: Published<Value>.Publisher) {
        let shown = expectation(description: "published")
        let subscription = publisher.first { $0 == value }.sink { _ in shown.fulfill() }
        wait(for: [shown], timeout: 10)
        subscription.cancel()
    }

    func testTheCueFollowsTheItemAndThePart() {
        let image = media(.image, "Media/a.png")
        let enter = ProgramPosition(item: "a", part: 0, section: "v1", songBackground: image, partBackground: nil)
        XCTAssertEqual(backgroundCue(previous: nil, current: enter), image, "entering a song item gives its default")
        XCTAssertEqual(backgroundCue(previous: nil, current: ProgramPosition(item: "a", part: 0, section: "c", songBackground: image, partBackground: navy)), navy, "the part wins")
        XCTAssertNil(backgroundCue(previous: enter, current: enter), "moving inside a part")
        XCTAssertEqual(backgroundCue(previous: enter, current: ProgramPosition(item: "a", part: 1, section: "c", songBackground: image, partBackground: navy)), navy)
        XCTAssertNil(backgroundCue(previous: enter, current: ProgramPosition(item: "a", part: 1, section: "v2", songBackground: image, partBackground: nil)), "a part without one")
        XCTAssertNil(backgroundCue(previous: enter, current: ProgramPosition(item: "b", part: 0, section: "v1", songBackground: nil, partBackground: nil)), "a song without one")

        XCTAssertEqual(Background(cue: navy, library: folder), .color("#0B1F3A"))
        XCTAssertEqual(Background(cue: image, library: folder), .image(folder.appendingPathComponent("Media/a.png")), "a missing file is checked off the main thread")
        XCTAssertNil(Background(cue: media(.image, "../outside.png"), library: folder))
    }

    func testASongDefaultAndAPartBackgroundGoOnAirOnTheirFirstSlides() throws {
        let state = running(SongBackgrounds(defaultBackground: media(.image, "Media/a.png"), sections: ["c": navy]))
        let image = try png("a.png")
        state.perform(.nextSlide)
        settle(state)
        XCTAssertEqual(state.background, .image(image), "the song's default goes on air with it")
        state.perform(.nextSlide)
        XCTAssertEqual(state.background, .image(image))
        state.perform(.nextSlide)
        XCTAssertEqual(state.background, .color("#0B1F3A"), "the chorus switches on its first slide")
        state.perform(.clearBackground)
        state.perform(.nextSlide)
        XCTAssertEqual(state.background, .none, "moving within the part never fires again, so Clear Background holds")
        state.perform(.nextSlide)
        XCTAssertEqual(state.background, .none, "leaving the part does not undo it")
        state.perform(.previousSlide)
        XCTAssertEqual(state.background, .color("#0B1F3A"), "going back into the part fires again")
        state.perform(.goToSlide(6))
        state.perform(.setBackground(.color("#2B2B2B")))
        state.perform(.previousSlide)
        settle(state)
        XCTAssertEqual(state.background, .image(image), "going back into the song is entering it; its last part has none")
    }

    func testACueImageShowsOnceDecodedUnlessAnotherWasChosen() throws {
        for chosen in [nil, Background.color("#2B2B2B")] {
            let state = running(SongBackgrounds(defaultBackground: media(.image, "Media/a.png"))), image = try png("a.png")
            state.fileQueue.suspend()
            state.perform(.goToSlide(0))
            XCTAssertEqual(state.shownLines, state.program.slides[0].slide.lines, "the words go live")
            XCTAssertEqual(state.background, .none)
            chosen.map { state.perform(.setBackground($0)) }
            state.fileQueue.resume()
            settle(state)
            XCTAssertEqual(state.background, chosen ?? .image(image))
            // Missing again when the next plan opens, so it is not decoded ahead.
            try FileManager.default.removeItem(at: image)
        }
    }

    /// S1d: a cue image still decoding never shows over a newer slide whose cue chose another image.
    func testACueImageStillDecodingNeverShowsOverANewerCue() throws {
        let state = running(SongBackgrounds(defaultBackground: media(.image, "Media/a.png"), sections: ["c": media(.image, "Media/b.png")]))
        let a = try png("a.png"), b = try png("b.png")
        var published: [Background] = []
        let subscription = state.$background.dropFirst().sink { published.append($0) }
        state.fileQueue.suspend()
        state.perform(.goToSlide(0))
        state.perform(.goToSlide(2))
        state.fileQueue.resume()
        settle(state)
        subscription.cancel()
        XCTAssertEqual(state.background, .image(b))
        XCTAssertFalse(published.contains(.image(a)), "the first cue's image never shows over the chorus")
    }

    /// A temporary folder outside the test's library, removed after the test.
    private func otherFolder() throws -> URL {
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("GSSBackgroundCueTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: other) }
        return other
    }

    /// Goes to a slide with the file queue suspended, so a cue can only apply an image already decoded.
    private func goWithoutFileWork(_ state: AppState, to slide: Int) {
        state.fileQueue.suspend()
        state.perform(.goToSlide(slide))
        state.fileQueue.resume()
    }

    /// S1d: the next item's cue image is decoded ahead, so going live applies it at once, with the file queue busy.
    func testGoingLiveWithAPrefetchedCueImageAppliesItAtOnce() throws {
        let image = try png("a.png"), state = running(SongBackgrounds(defaultBackground: media(.image, "Media/a.png")))
        goWithoutFileWork(state, to: 0)
        XCTAssertEqual(state.shownLines, state.program.slides[0].slide.lines)
        XCTAssertEqual(state.background, .image(image))
        XCTAssertNotNil(state.backgroundImage)
    }

    /// S1d: only the live and next items' images are decoded ahead; a third item's waits until it is next, and one that leaves the window is released.
    func testOnlyTheLiveAndNextItemsImagesAreDecodedAhead() throws {
        let state = AppState(), names = ["a", "b", "c"]
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let images = try names.map { try png("\($0).png") }
        let songs = names.map { song("Song \($0) Invented", SongBackgrounds(defaultBackground: media(.image, "Media/\($0).png"))) }
        state.perform(.openPlan(Plan(title: "Invented", items: zip(names, songs).map { PlanItem(id: $0, kind: .song, song: $1.id) }), songs: songs))
        let first = (0..<3).map { state.program.range(of: $0).lowerBound }
        state.perform(.goToSlide(first[0]))
        settle(state)
        for image in images { try FileManager.default.removeItem(at: image) }
        state.fileQueue.suspend()
        state.perform(.goToSlide(first[1]))
        XCTAssertEqual(state.background, .image(images[1]), "the next item's image was decoded ahead")
        state.perform(.goToSlide(first[2]))
        XCTAssertEqual(state.background, .image(images[1]), "the third item's image was not decoded before it was next")
        state.perform(.goToSlide(first[0]))
        XCTAssertEqual(state.background, .image(images[1]), "the first item's image was released when it left the window")
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.background, .image(images[1]), "a file still missing shows nothing")
    }

    /// S1d: a file is decoded once, however often the window moves while it decodes; a cue going live then joins that decode.
    func testAnImageIsNeverDecodedTwice() throws {
        let state = AppState(), morning = song("Morning Invented", SongBackgrounds(defaultBackground: media(.image, "Media/a.png")))
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let image = try png("a.png"), larger = try Data(contentsOf: png("larger.png", width: 8))
        state.fileQueue.suspend()
        state.perform(.openPlan(Plan(title: "Invented", items: [PlanItem(id: "morning", kind: .song, song: morning.id)]), songs: [morning]))
        // Any decode of a.png asked for after this reads the larger image.
        state.fileQueue.async { try? larger.write(to: image) }
        state.perform(.setServiceInfo(title: "Invented Again", date: "2026-01-04"))
        state.perform(.goToSlide(0))
        state.fileQueue.resume()
        settle(state)
        XCTAssertEqual(state.backgroundImage?.width, 4, "going live joined the decode started when the plan opened")
        state.perform(.clearBackground)
        state.fileQueue.suspend()
        state.perform(.setBackground(.image(image)))
        state.fileQueue.resume()
        XCTAssertEqual(state.backgroundImage?.width, 4, "the window moving again never decoded the file again")
    }

    /// S1d: a decode ahead whose item left the window keeps its turn once an operator's choice joined it, so that image applies before the new
    /// window's decodes and is never queued behind them.
    func testADecodeAheadAChoiceJoinedKeepsItsTurn() throws {
        let state = AppState(), names = ["a", "b", "c", "d"]
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let images = try names.map { try png("\($0).png") }, larger = try Data(contentsOf: png("larger.png", width: 8))
        let songs = names.map { song("Song \($0) Invented", SongBackgrounds(defaultBackground: media(.image, "Media/\($0).png"))) }
        state.fileQueue.suspend()
        state.perform(.openPlan(Plan(title: "Invented", items: zip(names, songs).map { PlanItem(id: $0, kind: .song, song: $1.id) }), songs: songs))
        state.perform(.goToSlide(state.program.range(of: 0).lowerBound))
        state.perform(.goToSlide(state.program.range(of: 2).lowerBound))
        // A decode of a.png that runs after the new window's (c.png, d.png) reads the larger image.
        state.fileQueue.async { try? larger.write(to: images[0]) }
        state.perform(.setBackground(.image(images[0])))
        state.fileQueue.resume()
        settle(state)
        settle(state)
        XCTAssertEqual(state.background, .image(images[0]))
        XCTAssertEqual(state.backgroundImage?.width, 4, "the choice joined a.png's decode at its turn, before the new window's")
    }

    /// S1d: a decode ahead skipped because its item left the window is decoded again when the item comes back before the skip is known.
    func testASkippedDecodeAheadWhoseFileCameBackIsDecodedAgain() throws {
        let state = AppState(), morning = song("Morning Invented", SongBackgrounds(defaultBackground: media(.image, "Media/a.png")))
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let image = try png("a.png"), talk = { PlanItem(id: $0, kind: .item, title: "Talk \($0)") }
        state.perform(.openPlan(Plan(title: "Invented", items: [talk("p"), PlanItem(id: "morning", kind: .song, song: morning.id), talk("q"), talk("r")]), songs: [morning]))
        state.fileQueue.suspend()
        state.perform(.goToSlide(0))
        state.perform(.goToSlide(state.program.range(of: 2).lowerBound))
        state.fileQueue.resume()
        state.fileQueue.sync {}
        state.perform(.goToSlide(0))
        settle(state)
        settle(state)
        goWithoutFileWork(state, to: state.program.range(of: 1).lowerBound)
        XCTAssertEqual(state.background, .image(image), "a.png was decoded ahead again once its item was next again")
    }

    /// S1d: going to a part with its own background on an item not decoded ahead queues that part's image before the song's default.
    func testGoingToAPartQueuesItsImageFirst() throws {
        let state = AppState()
        let morning = song("Morning Invented", SongBackgrounds(defaultBackground: media(.image, "Media/a.png"), sections: ["c": media(.image, "Media/c.png")]))
        state.perform(.chooseLibraryFolder(folder))
        settle(state)
        let chorus = try png("c.png")
        _ = try png("a.png")
        state.perform(.openPlan(Plan(title: "Invented", items: [PlanItem(id: "p", kind: .item, title: "Talk"), PlanItem(id: "morning", kind: .song, song: morning.id)]),
                                songs: [morning]))
        var cachedWhenShown: [String] = []
        let subscription = state.$background.sink { if $0 == .image(chorus) { cachedWhenShown = state.cueImages.keys.map(\.lastPathComponent) } }
        state.fileQueue.suspend()
        state.perform(.goToSlide(try XCTUnwrap(state.program.slides.firstIndex { $0.item == 1 && $0.sectionID == "c" })))
        state.fileQueue.resume()
        settle(state)
        subscription.cancel()
        XCTAssertEqual(cachedWhenShown, ["c.png"], "the chorus image was decoded before the song's default")
        XCTAssertEqual(Set(state.cueImages.keys.map(\.lastPathComponent)), ["a.png", "c.png"])
    }

    /// S1d: the live slide's cue image is decoded ahead first, then the rest of the live item's, then the next item's, each once.
    func testTheLiveCueImageIsDecodedAheadFirst() {
        let morning = song("Morning Invented", SongBackgrounds(defaultBackground: media(.image, "Media/a.png"),
                                                               sections: ["v1": media(.image, "Media/b.png"), "c": media(.image, "Media/c.png")]))
        let evening = song("Evening Invented", SongBackgrounds(defaultBackground: media(.image, "Media/a.png"), sections: ["c": media(.image, "Media/d.png")]))
        let program = Program(plan: Plan(title: "Invented", items: [PlanItem(id: "morning", kind: .song, song: morning.id),
                                                                    PlanItem(id: "evening", kind: .song, song: evening.id)]),
                              songs: [morning.id: morning, evening.id: evening], mode: .separateSlides)
        XCTAssertEqual(program.cueImageFiles(of: [0, 1], first: media(.image, "Media/c.png"), library: folder).map(\.lastPathComponent),
                       ["c.png", "a.png", "b.png", "d.png"])
    }

    /// S1d: choosing another library folder decodes ahead the cue images it holds.
    func testChoosingAnotherLibraryFolderDecodesItsCueImagesAhead() throws {
        let state = running(SongBackgrounds(defaultBackground: media(.image, "Media/a.png")))
        let other = try otherFolder(), image = try png("a.png", library: other)
        state.perform(.chooseLibraryFolder(other))
        // The folder opens, then its cue images are decoded ahead.
        settle(state)
        settle(state)
        goWithoutFileWork(state, to: 0)
        XCTAssertEqual(state.background, .image(image))
    }

    /// S1d: a cue whose file was missing has its image decoded ahead once the file is imported, by Media or by the song background picker.
    func testAnImportedFileIsDecodedAheadForACueThatMissedIt() throws {
        for picker in [false, true] {
            let state = running(SongBackgrounds(defaultBackground: media(.image, "Media/a.png"))), file = try png("a.png", library: try otherFolder())
            if picker {
                state.perform(.loadSong(try XCTUnwrap(state.program.songs.values.first { $0.title == "Morning Invented" })))
                state.perform(.setSongBackground(section: nil, file: file))
                // The file is imported, then its image is decoded ahead.
                settle(state)
            } else {
                state.perform(.importMedia([file]))
                waitFor(false, state.$isImportingMedia)
            }
            settle(state)
            goWithoutFileWork(state, to: 0)
            XCTAssertEqual(state.background, .image(folder.appendingPathComponent("Media/a.png")), picker ? "picker" : "import")
            try FileManager.default.removeItem(at: folder.appendingPathComponent("Media/a.png"))
        }
    }

    /// A cue never fires while a full-screen video's file is still checked, as while it prepares or plays; once the video that won over a
    /// newer failed choice has ended, cues fire again.
    func testNoCueFiresWhileAFullScreenVideoIsChecked() throws {
        let state = running(SongBackgrounds(sections: ["c": navy]), sequence: ["v1", "c"]), film = try clip("film.mp4", frames: 24 * 30)
        let text = folder.appendingPathComponent("notes.mp4")
        try Data("Invented placeholder words".utf8).write(to: text)
        state.perform(.nextSlide)
        state.perform(.playFullScreen(film))
        state.perform(.playFullScreen(text))
        var item = state.program.plan.items[0]
        item.sequence = ["c", "v1"]
        state.perform(.updatePlanItem(at: 0, item))
        XCTAssertEqual(state.background, .none, "the live slide is now the chorus, but the video being checked holds the cue")
        waitFor(film, state.$fullScreenVideo)
        state.fullScreenPlayer?.onEnd?()
        state.perform(.goToSlide(2))
        state.perform(.previousSlide)
        XCTAssertEqual(state.background, .color("#0B1F3A"), "entering the chorus after the video ended fires its cue")
    }

    func testAManualBackgroundHoldsUntilTheNextCueAndSongsWithoutOneLeaveIt() {
        let state = running(SongBackgrounds(sections: ["c": navy]))
        state.perform(.nextSlide)
        XCTAssertEqual(state.background, .none, "a song with no default leaves the background")
        state.perform(.setBackground(.color("#2B2B2B")))
        state.perform(.nextSlide)
        XCTAssertEqual(state.background, .color("#2B2B2B"))
        state.perform(.nextSlide)
        XCTAssertEqual(state.background, .color("#0B1F3A"), "the next cue replaces the operator's choice")
        state.perform(.setBackground(.color("#000000")))
        for slide in 4...8 {
            state.perform(.goToSlide(slide))
            XCTAssertEqual(state.background, .color("#000000"), "a plain item and a song without backgrounds leave it")
        }
    }

    func testAMissingFileIsSkipped() {
        let state = running(SongBackgrounds(defaultBackground: media(.video, "Media/missing.mp4"), sections: ["c": media(.image, "Media/gone.png")]))
        state.perform(.setBackground(.color("#2B2B2B")))
        for slide in 0...3 { state.perform(.goToSlide(slide)) }
        settle(state)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(state.background, .color("#2B2B2B"))
    }

    func testTheSameVideoKeepsPlaying() throws {
        let loop = media(.video, "Media/loop.mp4")
        let state = running(SongBackgrounds(defaultBackground: loop, sections: ["c": loop]))
        let url = try clip("loop.mp4")
        state.perform(.nextSlide)
        waitFor(.video(url), state.$background)
        let video = try XCTUnwrap(state.backgroundVideo), player = video.player
        state.perform(.goToSlide(2))
        state.perform(.goToSlide(4))
        state.perform(.previousSlide)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(state.backgroundVideo === video)
        XCTAssertTrue(state.backgroundVideo?.player === player, "a repeated cue never restarts the video")
        XCTAssertEqual(player.rate, 1)
    }

    func testNoCueFiresDuringAFullScreenVideo() throws {
        let state = running(SongBackgrounds(sections: ["c": navy]), sequence: ["v1", "c"])
        let film = try clip("film.mp4", frames: 24 * 30)
        state.perform(.nextSlide)
        state.perform(.playFullScreen(film))
        waitFor(film, state.$fullScreenVideo)
        var item = state.program.plan.items[0]
        item.sequence = ["c", "v1"]
        state.perform(.updatePlanItem(at: 0, item))
        XCTAssertEqual(state.programIndex, 0)
        XCTAssertEqual(state.background, .none, "the live slide is now the chorus, but the video holds the cue")
        state.perform(.stopVideo)
        state.perform(.goToSlide(2))
        state.perform(.previousSlide)
        XCTAssertEqual(state.background, .color("#0B1F3A"), "the next transition after it fires")
    }

    func testPresentationAndPlainSlidesCueNothing() {
        let deck = Presentation(title: "Invented Deck", slides: [PresentationSlide(id: "s1", elements: [])])
        let morning = song("Morning Invented", SongBackgrounds(defaultBackground: navy))
        let plan = Plan(title: "Invented", items: [PlanItem(id: "morning", kind: .song, song: morning.id),
                                                   PlanItem(id: "deck", kind: .presentation, presentation: deck.id),
                                                   PlanItem(id: "talk", kind: .item, title: "Talk")])
        let program = Program(plan: plan, songs: [morning.id: morning], presentations: [deck.id: deck], mode: .separateSlides)
        let song = program.cuePosition(at: 0), slides = program.slides.indices.filter { program.slides[$0].item > 0 }
        XCTAssertEqual(song?.songBackground, navy)
        XCTAssertEqual(song?.section, program.slides[0].sectionID)
        for index in slides {
            let position = program.cuePosition(at: index)
            XCTAssertNil(position?.songBackground)
            XCTAssertNil(position?.partBackground)
            XCTAssertNil(backgroundCue(previous: song, current: position!), "a presentation or plain item leaves the background")
        }
        XCTAssertNil(program.cuePosition(at: program.slides.count))
    }
}
