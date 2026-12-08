import Combine
import CoreGraphics
import Foundation
import GSSCore
import GSSLibrary
import os
import UniformTypeIdentifiers

/// The two modes of the main window.
public enum AppMode: CaseIterable, Sendable {
    case prepare, live
}

/// A change to the app state; every change goes through a command (ADR 0006, rule 1).
public enum AppCommand: Equatable, Sendable {
    case setMode(AppMode)
    case nextSlide, previousSlide
    case goToSlide(Int)
    case clearSlide, clearAll
    case selectPart(Int)
    case setLines(sectionID: String, lines: [String])
    case showAudienceOutput(Bool)
    case selectOutputScreen(ScreenID?)
    /// Shows or hides the key output, like the audience output; a display holds one output, so choosing one moves the other output off it.
    case showKeyOutput(Bool)
    case selectKeyOutputScreen(ScreenID?)
    /// Shows or hides the stage output, like the key output; a display holds one output, so choosing one moves another output off it.
    case showStageOutput(Bool)
    case selectStageOutputScreen(ScreenID?)
    /// Sets the key color, saved in the settings; anything but `#RRGGBB` is ignored.
    case setKeyColor(String)
    /// Makes a song the one prepared, from its first part; a song without slides is ignored. It never changes what is on air.
    case loadSong(Song)
    /// Makes a plan the program, with the songs and presentations its items refer to; nothing is on air until Next or a slide click.
    case openPlan(Plan, songs: [Song], presentations: [Presentation] = [])
    /// Shows a plan item's slides in the Live grid without putting them on air; nil or the live item returns to it, an item without slides is ignored.
    case previewItem(Int?)
    /// Adds a song file of the library to the plan, after the live item or at the end; it never goes on air by itself.
    /// The file is read off the main thread, so this and the other commands that read files finish after `perform` returns.
    case addToService(URL, position: ServicePosition)
    /// Adds a presentation file of the library to the plan as a presentation item, like `addToService`; it never goes on air by itself.
    case addPresentationToService(URL, position: ServicePosition)
    /// Edits the order of the default arrangement: a part moves to a final position, a section is inserted (repeated) at a position,
    /// a part leaves the order (never the last one), or a new section of a kind is created at a position. Invalid indexes are ignored.
    case moveArrangementItem(from: Int, to: Int)
    case insertArrangementItem(sectionID: String, at: Int)
    case removeArrangementItem(at: Int)
    case addSection(kind: SongSectionKind, at: Int)
    /// Chooses how Live shows repeated parts, saved in the settings; the live slide stays on the same part.
    case setRepetitionMode(RepetitionMode)
    /// Makes a folder the library, creating its layout when the folder is empty, and saves it in the settings; a refused folder is reported in `alert`.
    /// The folder is opened off the main thread, so it becomes `libraryFolder` after `perform` returns; a library read or write asked for after it already uses it.
    case chooseLibraryFolder(URL)
    /// Saves the current song in the library, creating the library the first time; a failure is reported in `alert`.
    case saveSong
    /// Opens the most recently modified song of the library when the folder holds one; never creates the library.
    case openMostRecentSong
    /// Opens the search index of the library folder off the main thread, reconciles it with the files, then lists its songs; never creates the library.
    case openLibraryIndex
    /// Filters the library list: songs whose words start with the words of the text, ignoring case and accents; every song when it has none.
    case setLibrarySearch(String)
    /// Opens a song file of the library; a file that cannot be read is reported in `alert`.
    case openLibrarySong(URL)
    /// File > Open Song…: reads an OpenLyrics or plain text file off the main thread, after the reads and saves asked for before it, and makes it the prepared
    /// song like `loadSong`; a file that cannot be opened, or the verses left out, are reported in `alert`. A newer song request drops it.
    case openSongFile(URL)
    /// Sets the background of the media layer; a color that is not `#RRGGBB` or a file that is not a readable image or video is ignored.
    /// An image is decoded here, and a video prepared, before it shows.
    case setBackground(Background)
    /// Takes the background off and leaves the slide.
    case clearBackground
    /// Lists the images and videos of the library off the main thread; a missing library lists none.
    case loadMedia
    /// Copies images and videos into the library off the main thread, then lists them; the files that could not be added are named in one alert.
    case importMedia([URL])
    /// Plays a local video once, full screen with sound, over the audience outputs; anything but a playable video is ignored.
    /// It is prepared before it shows; the lyrics hide and the background waits, paused, until it ends or Stop Video. Another one replaces it.
    case playFullScreen(URL)
    /// Pauses or resumes the full-screen video.
    case toggleVideoPause
    /// Moves the full-screen video by some seconds, or to a position in seconds, clamped to the video.
    /// (Two cases named `seekVideo` cannot be matched apart by Swift's patterns, so the second has its own name.)
    case seekVideo(by: Double)
    case setVideoPosition(Double)
    /// Stops the full-screen video; the lyrics, unless cleared, and the background come back.
    case stopVideo

    /// Starts an empty service titled "Service" dated today; it is not saved until Save Service.
    case newService
    /// Starts a service dated today with a template's items and a new id; the template file is not changed.
    case newServiceFromTemplate(URL)
    /// Opens a service file with the songs the library holds, read off the main thread while `isServiceLoading`; a newer service request, or going on air, clearing
    /// or editing the plan first, drops it.
    /// Items whose song or arrangement is missing are reported in `alert`.
    case openService(URL)
    /// Opens the most recently changed dated service of the library, else starts a new one; never creates the library.
    case openLaunchService
    /// Saves the service in the library, creating the library the first time; it is marked saved once written, if unchanged since. A failure is reported in `alert`.
    case saveService
    /// Changes the title, the `YYYY-MM-DD` date and, unless nil, the `HH:MM` start time of the service, saved as the first of its times
    /// (an empty one removes it); an empty title, an invalid date or an invalid start time is ignored.
    case setServiceInfo(title: String, date: String, start: String? = nil)

    /// Moves a plan item to a final place; the live slide, the preview and the selection stay on their items.
    case movePlanItem(from: Int, to: Int)
    /// Removes a plan item; the item on air is never removed, and a removed selection is cleared.
    case removePlanItem(at: Int)
    /// Inserts an item into the plan; an item that makes the plan invalid, such as one with a used id, is ignored.
    case insertPlanItem(PlanItem, at: Int)
    /// Chooses the plan item Prepare edits, or nil for the song builder.
    case selectPlanItem(Int?)
    /// Replaces a plan item, for this service only: a song item's sequence or arrangement never changes the song. Invalid items are ignored.
    case updatePlanItem(at: Int, PlanItem)
    /// Sets how every image of a presentation of the service fills the screen, saved in its library file; the program follows once it is written and the
    /// live slide stays. A presentation not in the service is ignored; a failure is reported in `alert` and changes nothing.
    case setPresentationScaling(id: UUID, PresentationImageScaling)

    /// Sets the prepared song's background, saved with the song: a nil section is the song default, a section id that part's, and a nil file removes it.
    /// A file outside the library is imported first, off the main thread, into the song still prepared; a refused file is reported in `alert` and changes nothing.
    /// Nothing goes on air.
    case setSongBackground(section: String?, file: URL?)

    /// Resume Service, the one action of the resume offer (ADR 0013, section 1): reads the recorded service file again and restores what is on air.
    case resumeService
    /// Hides the resume offer, or the list of what a resume could not restore; changes nothing else.
    case dismissResume

    /// Resolves the conflict of the item with this id in `conflicts` (ADR 0013, section 2); Keep My Version is asked for only after the operator confirms.
    case resolveConflict(UUID, ConflictChoice)
    /// Reads both versions of the item in conflict with this id into `conflictVersions`, on `fileQueue` after the saves asked for before it, for the
    /// conflict view; a newer request, or a change of its conflict meanwhile, drops it, and an item not in conflict clears them.
    case compareConflict(UUID)
}

/// A file of the library the list cannot show, with the localized reason.
public struct LibraryProblem: Equatable, Sendable {
    public let file, reason: String
}

/// A failure the window shows to the operator, already localized.
public struct AppAlert: Equatable, Sendable {
    public let title, message: String
}

/// A display, by its Core Graphics display ID.
public typealias ScreenID = UInt32

/// The state the interface shows, changed only by `perform(_:)`, on the main actor (ADR 0012, rule 2).
@MainActor public final class AppState: ObservableObject {
    @Published public private(set) var mode: AppMode = .prepare
    /// The live slide within `slides` when the live item shows exactly the prepared song's slides, else -1.
    @Published public private(set) var liveIndex = 0
    /// The plan Live runs, with its songs and slides; nothing else goes on air.
    @Published public private(set) var program: Program
    /// The live slide, an index into `program.slides`; -1 before the first slide, with nothing on air.
    @Published public private(set) var programIndex = 0
    /// The plan item the Live grid previews, not on air; nil follows the live item.
    @Published public private(set) var previewItem: Int?
    @Published public private(set) var isCleared = false
    @Published public private(set) var song: Song
    @Published public private(set) var parts: [SongPart]
    @Published public private(set) var slides: [LiveSlide]
    /// The part being edited in Prepare mode, as an index into `parts`.
    @Published public private(set) var selectedPart = 0
    /// Whether the audience output covers its display; only with a display chosen.
    @Published public private(set) var isAudienceOutputShown = false
    /// The display chosen for the audience output.
    @Published public private(set) var outputScreen: ScreenID?
    /// Whether the key output covers its display; only with a display chosen.
    @Published public private(set) var isKeyOutputShown = false
    /// The display chosen for the key output.
    @Published public private(set) var keyOutputScreen: ScreenID?
    /// Whether the stage output covers its display; only with a display chosen.
    @Published public private(set) var isStageOutputShown = false
    /// The display chosen for the stage output.
    @Published public private(set) var stageOutputScreen: ScreenID?
    /// The color behind the words on the key output, as `#RRGGBB`.
    @Published public private(set) var keyColor: String
    /// How Live shows repeated parts.
    @Published public private(set) var repetitionMode: RepetitionMode
    /// The library folder songs are saved to.
    @Published public private(set) var libraryFolder: URL
    /// The songs of the library that match `librarySearch`: by title, or best match first while searching.
    @Published public private(set) var librarySongs: [SongMatch] = []
    @Published public private(set) var librarySearch = ""
    /// The presentations of the library, in file name order; listed off the main thread whenever the library index opens.
    @Published public private(set) var libraryPresentations: [StoredPresentation] = []
    /// Invalid files and files that share a song `id`, by file name.
    @Published public private(set) var libraryProblems: [LibraryProblem] = []
    /// Whether the index is being opened and reconciled off the main thread.
    @Published public private(set) var isLibraryLoading = false
    /// The last failure to show, set again for every new one; nil once the window closed it (`alertClosed`).
    @Published public private(set) var alert: AppAlert?
    /// Where settings changes are saved; nil keeps them in memory.
    private let settings: AppSettings?
    /// Where the index of a library is kept; nil keeps no index and the list empty.
    private let indexURL: (@Sendable (Library) throws -> URL)?
    /// The serial queue every index load runs on, so two loads never open the same index file at once.
    private let indexQueue: DispatchQueue
    private var index: LibraryIndex?
    private var invalidFiles: [LibraryProblem] = []
    /// Counts index loads, so a load that finishes after the library changed is dropped.
    private var libraryLoads = 0

    /// The library file the current song was opened from or saved to; nil for a song from elsewhere.
    @Published public private(set) var openSongFile: URL?
    /// The serial queue song, presentation and service files are read on, off the main thread (ADR 0012, rule 3); results come back in request order.
    let fileQueue = DispatchQueue(label: "GSS files")
    /// Whether a service is being read and resolved off the main thread.
    @Published public private(set) var isServiceLoading = false
    /// Count song and service requests, so a read that finishes after a newer request is dropped.
    private var songLoads = 0, serviceLoads = 0
    /// Count presentation and plan lists, so a list that finishes after a newer one is dropped.
    private var presentationLoads = 0, planLoads = 0
    /// The library's services and templates, for the File menu, listed off the main thread when the library opens, after a service is saved and when a
    /// service menu opens; nil until listed and once another folder is chosen, so the menus never offer the plans of another library.
    @Published private(set) var libraryPlans: PlanListing?
    /// The library folder chosen last that opened, set on `fileQueue`, where library reads and writes read it, so they follow a choice still opening (S1c, S1f).
    private let chosenFolder: OSAllocatedUnfairLock<URL>
    /// Counts failed writes, so quitting knows whether the writes it waited for succeeded; other failures never count.
    private var writeFailures = 0
    /// The hash of each song, plan and presentation file read or written, used only on `fileQueue`, so a save never overwrites a file changed
    /// elsewhere (ADR 0013, section 2). A read is recorded once it is applied, so a load that is dropped never lets a save overwrite.
    private let saveCheck = SaveCheck()
    /// Counts the background choices of each song and part, so an import that finishes after a newer choice for that part is dropped (S1c).
    private var songBackgroundChoices: [String: Int] = [:]
    /// The items whose save left a conflict copy in the library, by `id` (ADR 0013, section 2): set at once by a save in conflict and listed from
    /// the copies on disk whenever the library is listed, so they survive a relaunch; a resolution clears its item.
    @Published public private(set) var conflicts: [UUID: SaveConflict] = [:]
    /// Counts conflict lists, so a list that finishes after a newer one is dropped.
    private var conflictLoads = 0
    /// The two versions the conflict view compares (`compareConflict`), nil until read.
    @Published public private(set) var conflictVersions: ConflictVersions?
    /// Counts compare reads, so a read that finishes after a newer one is dropped.
    private var compareLoads = 0
    /// Whether the service on air shows another version than the one Keep My Version kept in its file: saving it is refused until it is opened
    /// again, so it never writes over the version kept.
    private var showsReplacedService = false
    /// Moves a discarded or replaced library file to the Trash, on `fileQueue`; tests use a folder of their own.
    private let trash: @Sendable (URL) throws -> Void
    /// Where such a file goes, in a folder per library, when its volume has no Trash; nil throws instead.
    private let discarded: URL?

    /// The file the service was opened from or saved to; nil for a service never saved.
    @Published public private(set) var serviceFile: URL? { didSet { recordPosition() } }
    /// Whether the plan changed since the service was opened, started or saved.
    @Published public private(set) var hasUnsavedServiceChanges = false
    /// The plan item Prepare edits instead of the prepared song; nil shows the song builder.
    @Published public private(set) var selectedPlanItem: Int?

    /// The background of the media layer, which slide changes and Clear Slide leave alone.
    @Published public private(set) var background: Background = .none
    /// The decoded image of an image background, set before `background` is published.
    public private(set) var backgroundImage: CGImage?
    /// The player of a video background, prepared before `background` is published and stopped when the background changes.
    private(set) var backgroundVideo: BackgroundVideo?
    /// The order of the background choices whose file is decoded or checked off the main actor.
    private let backgroundChoices = Choices()
    /// The decoded cue images of the live item and the next one, by file (S1d): each is decoded ahead on `fileQueue` as its own job and kept
    /// while it is in that window, so a cue going live usually only reads memory (ADR 0012, rule 4). Memory: up to about 33 MB per decoded
    /// image (4K 16:9, see `BackgroundImageLoader.maxPixelSize`), for every distinct cue image of the two items, so a song with a different
    /// background per part holds one per part. A file replaced on disk at the same path can show the image decoded before until it leaves the window.
    private(set) var cueImages: [URL: CGImage] = [:]
    /// The files of that window, and those of its cue images that failed or were missing, which decoding ahead skips until the library folder
    /// changes or media is imported; going live with their cue still tries them again.
    private var cueWindow: Set<URL> = [], failedCueImages: Set<URL> = []
    /// The images being decoded, with what waits for each, so a file is never decoded twice at once.
    private var decodingImages: [URL: [(CGImage?) -> Void]] = [:]
    /// The window's files, and those a cue or a choice joined the decode of, for the decodes ahead on `fileQueue`, which skip a file not in it.
    private let wantedCueImages = OSAllocatedUnfairLock(initialState: Set<URL>())

    /// The images and videos of the library's Media folder, loaded when Live opens and after an import.
    @Published public private(set) var mediaFiles: [MediaFile] = []
    /// Whether files are being copied into the library.
    @Published public private(set) var isImportingMedia = false
    /// The serial queue media is listed and imported on, off the main thread.
    let mediaQueue = DispatchQueue(label: "GSS media")
    /// Counts media lists, so a list that finishes after a newer one is dropped.
    private var mediaLoads = 0

    /// The video playing full screen with sound, or nil; while it plays the lyrics hide without a clear and the background waits.
    @Published public private(set) var fullScreenVideo: URL?
    @Published public private(set) var isVideoPaused = false
    /// The elapsed and total seconds of the full-screen video, for the transport.
    let videoClock = VideoClock()
    /// The player of the full-screen video, prepared before `fullScreenVideo` is published.
    private(set) var fullScreenPlayer: FullScreenVideo?
    /// The order of the full-screen choices; a stop by the operator drops them all, so a check that ends after it is dropped.
    private let fullScreenChoices = Choices()

    /// Where operator-level events and the causes of alerts are logged and journaled, and the watchdog's activity is named (ADR 0014).
    let diagnostics: Diagnostics
    /// How deep `perform` is, so a command another command performs is journaled as part of the operator's one.
    private var performing = 0
    /// Where the live position is recorded after every change on air, so a crash can resume it (ADR 0013, section 1).
    let recovery: Recovery
    /// Records the position again every 2 seconds while a full-screen video plays, so a crash resumes it near where it was.
    private var positionTimer: Timer?
    /// The position an unclean exit left, offered once per launch until resumed, dismissed, or something else goes on air (ADR 0013, section 1).
    @Published private(set) var resumeOffer: LivePosition?
    /// What the last resume could not restore, empty when it restored everything; nil before a resume and once dismissed.
    @Published private(set) var resumeProblems: [ResumeProblem]?
    /// Whether Resume Service is reading the service and preparing its media, until it restores or the operator's command stops it.
    @Published private(set) var isResuming = false
    /// Whether the record on disk is kept as the previous run left it: from launch until the previous run is read without an offer, or until the
    /// offer is dismissed, withdrawn or resumed, so a second crash before the operator chooses still offers it. The unclean-exit marker is unchanged.
    private var holdsRecord = true
    /// The background and full-screen choices a resume in progress made, which stopping it cancels.
    private var resumeChoices: (background: Int?, video: Int?) = (nil, nil)

    /// How long autosave waits after the last edit (ADR 0013, section 2); nil saves only on Save, as tests that do not test autosave expect.
    private let autosaveDelay: TimeInterval?
    /// The folder of the drafts of songs that do not validate, in the recovery folder; nil keeps none.
    private let drafts: URL?
    /// The id of the prepared song that does not validate and whether its draft is kept; nil once it is saved or another version is prepared.
    @Published public private(set) var draftSong: (id: UUID, kept: Bool)?
    /// The song edited since autosave or Save last asked to write it.
    private var unsavedSong: Song?
    /// The version of the prepared song its library file held when last read or written; the prepared song has edits while it differs,
    /// including those a save asked for has not written yet and those only kept as a draft, so a change elsewhere never replaces them.
    private var storedSong: Song?
    /// How many autosave writes failed in a row, by the English title of the write (`AutosaveWrite`), so each kind has its own run of failures.
    private var autosaveFailures: [String: Int] = [:]
    /// Whether the question before the service is replaced or the app quits is open; its answer decides whether the service is written.
    var asksAboutService = false
    /// Whether the operator answered Don't Save for the changes of the open service: autosave never writes them, until the service is edited
    /// again or another one starts; a cancelled quit keeps it (owner's rule).
    var discardsService = false
    /// The wait after the last edit.
    private(set) var autosaveTimer: Timer?
    /// Whether the library folder is watched with FSEvents while open (ADR 0007, rule 2); tests deliver changes to `libraryChanged` instead.
    private let watchesLibrary: Bool
    private(set) var watcher: LibraryWatcher?
    /// The folder watching last started for, even when it failed, so a failure is journaled once per folder.
    private var watchedFolder: URL?
    /// The bytes of each library file whose change was told (`tell`), so the same change is never told again.
    private var toldChanges: [URL: Data] = [:]

    public init(settings: AppSettings? = nil, indexURL: (@Sendable (Library) throws -> URL)? = nil, indexQueue: DispatchQueue = DispatchQueue(label: "GSS library index"),
                diagnostics: Diagnostics = Diagnostics(folder: nil), recovery: Recovery = Recovery(folder: nil),
                trash: (@Sendable (URL) throws -> Void)? = nil, discarded: URL? = nil, autosaveDelay: TimeInterval? = nil, drafts: URL? = nil, watchesLibrary: Bool = false) {
        // The Trash is the default in the body, not the parameter: Swift 6.1 (CI) crashes lowering a throwing closure as a default argument.
        let trash = trash ?? { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        (self.indexURL, self.indexQueue, self.diagnostics, self.recovery, self.trash, self.discarded) = (indexURL, indexQueue, diagnostics, recovery, trash, discarded)
        (self.autosaveDelay, self.drafts, self.watchesLibrary) = (autosaveDelay, drafts, watchesLibrary)
        let mode = settings?.repetitionMode ?? .separateSlides, parts = SongPart.parts(of: SampleSong.song, mode: mode)
        (song, self.parts, slides, repetitionMode, self.settings) = (SampleSong.song, parts, parts.flatMap(\.slides), mode, settings)
        // A plan with the sample song, run until a plan is opened.
        program = Program(plan: Plan(title: "Sample", items: [PlanItem(id: "sample", kind: .song, song: SampleSong.song.id)]), songs: [SampleSong.song.id: SampleSong.song], mode: mode)
        let folder = settings?.libraryFolder ?? AppSettings.defaultLibraryFolder
        (libraryFolder, chosenFolder) = (folder, OSAllocatedUnfairLock(initialState: folder))
        keyColor = settings?.keyColor ?? KeyColor.green.hex
        selectedPart = livePart
        recovery.previousRun { [weak self] previous in
            if previous.uncleanExit { diagnostics.record(DiagnosticEvent(name: "uncleanExit"), .app) }
            let offer = previous.uncleanExit ? previous.lastPosition.flatMap { $0.restoresNothing ? nil : $0 } : nil
            // A command that withdraws the offer may have run already; the offer is then not shown.
            DispatchQueue.main.async { [weak self] in if let self, self.holdsRecord { if let offer { self.resumeOffer = offer } else { self.releaseRecord() } } }
        }
    }

    /// The part of the prepared song that holds the live slide, or -1 when it is not on air.
    public var livePart: Int { liveIndex < 0 ? -1 : part(containing: liveIndex) }
    /// The part that holds a slide of the song.
    public func part(containing slide: Int) -> Int { parts.firstIndex { $0.slideRange.contains(slide) } ?? 0 }

    /// Whether resolving the conflict of item `id` other than by Keep My Version must wait: it would reopen or replace the service on air.
    public func waitsForOffAir(_ id: UUID) -> Bool { id == program.plan.id && isOnAir }
    /// Whether a slide of the program is live.
    public var isOnAir: Bool { program.slides.indices.contains(programIndex) }
    /// The plan item of the live slide.
    public var liveItem: Int? { isOnAir ? program.slides[programIndex].item : nil }
    /// The plan item Next goes to after the live item's slides.
    public var nextItem: Int? { program.slides.dropFirst(liveItem.map { program.range(of: $0).upperBound } ?? 0).first?.item }
    /// The live slide of the program; a blank one when nothing is on air.
    public var liveSlide: LiveSlide { isOnAir ? program.slides[programIndex].slide : LiveSlide(section: "", part: 0, partCount: 0, lines: []) }
    public var nextSlide: LiveSlide? { program.slides.indices.contains(programIndex + 1) ? program.slides[programIndex + 1].slide : nil }
    public var previousSlide: LiveSlide? { programIndex > 0 ? program.slides[programIndex - 1].slide : nil }
    /// The lines the outputs show: none while cleared.
    public var shownLines: [String] { isCleared || fullScreenVideo != nil ? [] : liveSlide.lines }
    /// The live program slide, with a presentation slide's image, scaling and notes; nil when nothing is on air.
    public var liveProgramSlide: ProgramSlide? { isOnAir ? program.slides[programIndex] : nil }
    /// The presentation image the outputs show: none while cleared or while a full-screen video plays, like the lyrics.
    public var shownImage: MediaReference? { isCleared || fullScreenVideo != nil ? nil : liveProgramSlide?.image }

    /// Applies a command; moves outside the song and words that leave a part empty are ignored, other moves end a clear. Clear All also clears the background.
    /// The audience output shows only with a display chosen, and clearing the display hides it.
    public func perform(_ command: AppCommand) {
        guard !editsItemInConflict(command) else { return command == .saveSong ? savePaused(song.id) : () }
        // Leaving the song, for another song or a plan item, saves at once (ADR 0013, section 2).
        switch command { case .loadSong, .openLibrarySong, .openMostRecentSong, .openSongFile, .selectPlanItem: autosave(); default: break }
        performing += 1
        let before = performing == 1 ? (index: programIndex, cleared: isCleared, outputs: outputsShown) : nil
        if before != nil { diagnostics.watchdog.setActivity(command.diagnosticName) }
        defer { performing -= 1; if let before { journal(command, since: before); recordPosition() } }
        if endsFullScreenVideo(command) { stopFullScreen() }
        if before != nil, isResuming, stopsResume(command) { stopResume() }
        if isServiceLoading, dropsServiceLoad(command) { (serviceLoads, isServiceLoading) = (serviceLoads + 1, false) }
        if before != nil, withdrawsResumeOffer(command) {
            if resumeOffer != nil { resumeOffer = nil }
            if holdsRecord, !isResuming { releaseRecord() }
        }
        switch command {
        case .setMode(let mode): if mode != self.mode { self.mode = mode }
        case .nextSlide: goToSlide(programIndex + 1)
        case .previousSlide: goToSlide(programIndex - 1)
        case .goToSlide(let index): goToSlide(index)
        case .clearSlide: if !isCleared { isCleared = true }
        case .clearAll:
            if !isCleared { isCleared = true }
            setBackground(.none)
        case .selectPart(let index): if parts.indices.contains(index), index != selectedPart { selectedPart = index }
        case .setLines(let sectionID, let lines): setLines(sectionID, lines)
        case .showAudienceOutput(let shown): if shown != isAudienceOutputShown, !shown || outputScreen != nil { isAudienceOutputShown = shown }
        case .selectOutputScreen(let screen):
            if screen == nil, isAudienceOutputShown { isAudienceOutputShown = false }
            if screen != nil, screen == keyOutputScreen { perform(.selectKeyOutputScreen(nil)) }
            if screen != nil, screen == stageOutputScreen { perform(.selectStageOutputScreen(nil)) }
            if screen != outputScreen { outputScreen = screen }
        case .showKeyOutput(let shown): if shown != isKeyOutputShown, !shown || keyOutputScreen != nil { isKeyOutputShown = shown }
        case .selectKeyOutputScreen(let screen):
            if screen == nil, isKeyOutputShown { isKeyOutputShown = false }
            if screen != nil, screen == outputScreen { perform(.selectOutputScreen(nil)) }
            if screen != nil, screen == stageOutputScreen { perform(.selectStageOutputScreen(nil)) }
            if screen != keyOutputScreen { keyOutputScreen = screen }
        case .showStageOutput(let shown): if shown != isStageOutputShown, !shown || stageOutputScreen != nil { isStageOutputShown = shown }
        case .selectStageOutputScreen(let screen):
            if screen == nil, isStageOutputShown { isStageOutputShown = false }
            if screen != nil, screen == outputScreen { perform(.selectOutputScreen(nil)) }
            if screen != nil, screen == keyOutputScreen { perform(.selectKeyOutputScreen(nil)) }
            if screen != stageOutputScreen { stageOutputScreen = screen }
        case .setKeyColor(let value):
            guard let color = KeyColor(hex: value) else { return }
            settings?.keyColor = color.hex
            if color.hex != keyColor { keyColor = color.hex }
        case .loadSong(let song):
            songLoads += 1
            load(song)
            if self.song == song { openSongFile = nil }
        case .openPlan(let plan, let songs, let presentations):
            program = Program(plan: plan, songs: Dictionary(songs.map { ($0.id, $0) }) { first, _ in first },
                              presentations: Dictionary(presentations.map { ($0.id, $0) }) { first, _ in first }, mode: repetitionMode)
            (programIndex, previewItem) = (-1, nil)
            if selectedPlanItem != nil { selectedPlanItem = nil }
            syncLiveIndex()
        case .previewItem(let item):
            guard let item, item != liveItem else { if previewItem != nil { previewItem = nil }; return }
            if !program.range(of: item).isEmpty, item != previewItem { previewItem = item }
        case .addToService(let url, let position): addToService(url, position: position)
        case .addPresentationToService(let url, let position):
            readInOrder({ try Presentation.decode(from: Data(contentsOf: url)) }) { [weak self] read in
                guard let self else { return }
                do {
                    let deck = try read.get()
                    self.add(PlanItem(id: UUID().uuidString.lowercased(), kind: .presentation, title: deck.title, presentation: deck.id), position, presentations: [deck.id: deck])
                } catch { self.fail(english: "The presentation could not be opened.", Strings.text("This file could not be read."), error) }
            }
        case .moveArrangementItem(let from, let to):
            editOrder { order in
                guard order.indices.contains(from), order.indices.contains(to), from != to else { return nil }
                order.insert(order.remove(at: from), at: to)
                return to
            }
        case .insertArrangementItem(let id, let index):
            editOrder { order in
                guard (0...order.count).contains(index), song.sections.contains(where: { $0.id == id }) else { return nil }
                order.insert((id, nil), at: index)
                return index
            }
        case .removeArrangementItem(let index):
            editOrder { order in
                guard order.indices.contains(index), order.count > 1 else { return nil }
                order.remove(at: index)
                return min(index, order.count - 1)
            }
        case .addSection(let kind, let index): addSection(kind, at: index)
        case .setRepetitionMode(let mode): setRepetitionMode(mode)
        case .chooseLibraryFolder(let folder):
            let chosen = chosenFolder
            readFiles({ _ = try Library.open(folder); chosen.withLock { $0 = folder } }) { [weak self] opened in
                guard let self else { return }
                self.library("The library folder could not be opened.") {
                    try opened.get()
                    self.diagnostics.record(DiagnosticEvent(name: "libraryChosen"), .library)
                    self.settings?.libraryFolder = folder
                    self.libraryFolder = folder
                    self.libraryPlans = nil
                    self.openLibraryIndex()
                    self.loadMedia()
                    self.retryCueImages()
                }
            }
        case .saveSong:
            // Save writes the current song, so the autosave waiting for it has nothing left to write; Save refuses a song that does not
            // validate, which autosave still keeps as a draft.
            if (try? song.validate()) != nil { unsavedSong = nil }
            saveInOrder { [weak self, requested = song] in self?.saveSong(requested) }
        case .openMostRecentSong:
            songLoads += 1
            let load = songLoads, chosen = chosenFolder
            readInOrder({ [saveCheck] () throws -> (Song, URL, FileRead?)? in
                let folder = chosen.withLock { $0 }
                guard Library.exists(at: folder), let recent = try Library.open(folder).songs().mostRecent else { return nil }
                // Read again for its bytes; a file gone or changed since the listing opens as listed, without a record.
                let read = (try? saveCheck.read(from: recent.url)).flatMap { read in (try? Song.decode(from: read.data)).map { ($0, read) } }
                return (read?.0 ?? recent.song, recent.url, read?.1)
            }) { [weak self] read in
                guard let self, load == self.songLoads else { return }
                self.library("The library folder could not be opened.") { try read.get().map { self.open($0.0, from: $0.1, read: $0.2) } }
            }
        case .openLibraryIndex: openLibraryIndex()
        case .setLibrarySearch(let text):
            librarySearch = text
            showLibrary()
        case .openLibrarySong(let url):
            songLoads += 1
            let load = songLoads
            readInOrder({ [saveCheck] () throws -> (Song, FileRead) in let read = try saveCheck.read(from: url); return (try Song.decode(from: read.data), read) }) { [weak self] read in
                guard let self, load == self.songLoads else { return }
                do { let (song, bytes) = try read.get(); self.open(song, from: url, read: bytes) } catch { self.fail(english: "The song could not be opened.", Strings.text("This file could not be read."), error) }
            }
        case .openSongFile(let url):
            songLoads += 1
            let load = songLoads
            readInOrder({ try SongFile.open(url) }) { [weak self] read in
                guard let self, load == self.songLoads else { return }
                do {
                    let opened = try read.get()
                    self.perform(.loadSong(opened.song))
                    if let skipped = SongFile.skippedAlert(opened.skipped) { self.alert = skipped }
                } catch { self.fail(english: "The song could not be opened.", SongFile.message(for: error), error, .import) }
            }
        case .setBackground(let background): setBackground(background)
        case .clearBackground: setBackground(.none)
        case .loadMedia: loadMedia()
        case .importMedia(let files): importMedia(files)
        case .playFullScreen(let url): playFullScreen(url)
        case .toggleVideoPause:
            guard let player = fullScreenPlayer?.player else { return }
            isVideoPaused ? player.play() : player.pause()
            isVideoPaused.toggle()
        case .seekVideo(let seconds): seekFullScreen(to: videoClock.elapsed + seconds)
        case .setVideoPosition(let seconds): seekFullScreen(to: seconds)
        case .stopVideo: stopFullScreen()
        case .setSongBackground(let section, let file): setSongBackground(section, file)
        case .resumeService: resumeService()
        case .dismissResume:
            (resumeOffer, resumeProblems) = (nil, nil)
            if holdsRecord, !isResuming { releaseRecord() }
        case .resolveConflict(let id, let choice): resolveConflict(id, choice)
        case .compareConflict(let id): compareConflict(id)
        default: performService(command)
        }
    }

    /// The service commands: new, from a template, open, save, its title and date, and the edits of its items.
    private func performService(_ command: AppCommand) {
        switch command {
        case .newService:
            let plan = Plan(title: Strings.text("Service"), date: ServiceDate.today, items: [])
            loadService { _ in (plan, nil, nil) }
        case .newServiceFromTemplate(let url):
            let today = ServiceDate.today
            loadService(unsaved: true) { _ in
                var plan = try Plan.decode(from: Data(contentsOf: url))
                (plan.id, plan.date, plan.externalIds) = (UUID(), today, nil)
                return (plan, nil, nil)
            }
        case .openService(let url): loadService { [saveCheck] _ in try Self.readPlan(url, saveCheck) }
        case .openLaunchService:
            let fresh = Plan(title: Strings.text("Service"), date: ServiceDate.today, items: [])
            loadService { [saveCheck] folder in
                let plans = Library.exists(at: folder) ? (try? Library.open(folder).plans().plans) ?? [] : []
                let latest = plans.filter { !$0.plan.isTemplate }.max { $0.modified < $1.modified }
                // As for the most recent song: a file gone or changed since the listing opens as listed, without a record.
                return latest.map { (try? Self.readPlan($0.url, saveCheck)) ?? ($0.plan, $0.url, nil) } ?? (fresh, nil, nil)
            }
        case .saveService: saveService()
        case .setServiceInfo(let title, let date, let start):
            var plan = program.plan
            (plan.title, plan.date) = (title.trimmingCharacters(in: .whitespacesAndNewlines), date)
            if let start { plan.times = times(plan.times, start: start.trimmingCharacters(in: .whitespaces)) }
            guard !plan.title.isEmpty, (try? plan.validate()) != nil, plan != program.plan else { return }
            planChanged(plan)
        case .movePlanItem(let from, let to):
            var plan = program.plan
            guard plan.items.indices.contains(from), plan.items.indices.contains(to), from != to else { return }
            plan.items.insert(plan.items.remove(at: from), at: to)
            editPlan(plan) { PlanEditing.moved($0, from: from, to: to) }
        case .removePlanItem(let index):
            var plan = program.plan
            guard plan.items.indices.contains(index), index != liveItem else { return }
            plan.items.remove(at: index)
            editPlan(plan) { $0 == index ? nil : $0 > index ? $0 - 1 : $0 }
        case .insertPlanItem(let item, let index):
            var plan = program.plan
            guard (0...plan.items.count).contains(index) else { return }
            plan.items.insert(item, at: index)
            editPlan(plan) { $0 >= index ? $0 + 1 : $0 }
        case .selectPlanItem(let index):
            if index.map(program.plan.items.indices.contains) ?? true, index != selectedPlanItem { selectedPlanItem = index }
        case .updatePlanItem(let index, let item):
            var plan = program.plan
            guard plan.items.indices.contains(index), plan.items[index] != item else { return }
            plan.items[index] = item
            editPlan(plan) { $0 }
        case .setPresentationScaling(let id, let scaling):
            guard program.presentations[id] != nil else { return }
            let check = saveCheck
            write("The presentation could not be saved.", { folder in
                guard Library.exists(at: folder), let edited = try Library.open(folder).setScaling(scaling, ofPresentation: id, checking: check) else { throw CocoaError(.fileNoSuchFile) }
                return edited
            }) { [weak self] edited in
                guard let self else { return }
                if self.program.presentations[id] != nil { self.rebuildProgram(presentations: self.program.presentations.merging([id: edited]) { $1 }) }
                self.loadPresentations()
            }
        default: break
        }
    }

    /// The times with the first one starting at `start`, a new one named "Service" when there is none; an empty start removes the first one.
    private func times(_ times: [PlanTime]?, start: String) -> [PlanTime]? {
        var times = times ?? []
        if start.isEmpty { times = Array(times.dropFirst()) } else if times.isEmpty { times = [PlanTime(name: Strings.text("Service"), start: start)] } else { times[0].start = start }
        return times.isEmpty ? nil : times
    }

    /// Applies a valid edited plan whose items moved as `moved` says (nil for a removed one), keeping the live slide, the preview and the selection on their items.
    private func editPlan(_ plan: Plan, moved: (Int) -> Int?) {
        guard (try? plan.validate()) != nil else { return }
        let live = liveItem, offset = live.map { programIndex - program.range(of: $0).lowerBound } ?? 0
        let (preview, selected) = (previewItem.flatMap(moved), selectedPlanItem.flatMap(moved))
        if preview != previewItem { previewItem = preview }
        if selected != selectedPlanItem { selectedPlanItem = selected }
        planChanged(plan)
        // `rebuildProgram` keeps the live slide at the item's old place; a moved live item keeps its slides, so it goes to the same slide at its new place.
        guard let live, let item = moved(live), item != live else { return }
        let range = program.range(of: item), index = range.lowerBound + min(offset, range.count - 1)
        if index != programIndex { programIndex = index }
        syncLiveIndex()
    }

    /// Whether a command puts something on air, clears, or edits the plan: a service still loading is then dropped, as a newer request
    /// would drop it, so it never takes what is on air off the screens or overwrites the edit later. Adds are read after the load, so they wait for it.
    /// Pausing or seeking a video and saving change nothing the load would undo, so they keep it.
    private func dropsServiceLoad(_ command: AppCommand) -> Bool {
        switch command {
        case .nextSlide, .previousSlide, .goToSlide, .clearSlide, .clearAll, .setBackground, .clearBackground, .playFullScreen, .stopVideo,
             .setServiceInfo, .movePlanItem, .removePlanItem, .insertPlanItem, .updatePlanItem, .setPresentationScaling: return true
        default: return false
        }
    }

    /// Whether a command edits or saves the prepared song, the service or a presentation while it is in `conflicts`: it is refused, so nothing of
    /// it changes until the conflict view resolves it (ADR 0013, section 2). Adds to the service are refused by `add`, its saves by `saveService`.
    private func editsItemInConflict(_ command: AppCommand) -> Bool {
        switch command {
        case .setLines, .moveArrangementItem, .insertArrangementItem, .removeArrangementItem, .addSection, .setSongBackground, .saveSong: conflicts[song.id] != nil
        case .setServiceInfo, .movePlanItem, .removePlanItem, .insertPlanItem, .updatePlanItem: conflicts[program.plan.id] != nil
        case .setPresentationScaling(let id, _): conflicts[id] != nil
        default: false
        }
    }

    /// Whether an operator's command puts something on air or opens another service, so the resume offer no longer matches.
    private func withdrawsResumeOffer(_ command: AppCommand) -> Bool {
        switch command {
        case .nextSlide, .previousSlide, .goToSlide, .setBackground, .playFullScreen, .showAudienceOutput(true), .showKeyOutput(true), .showStageOutput(true),
             .openService, .newService, .newServiceFromTemplate: return true
        default: return false
        }
    }

    /// Whether an operator's command stops a resume in progress: one that changes what is on air (a slide, a clear, the background, the video or
    /// an output), opens another service, or drops the service the resume reads.
    private func stopsResume(_ command: AppCommand) -> Bool {
        switch command {
        case .nextSlide, .previousSlide, .goToSlide, .clearSlide, .clearAll, .setBackground, .clearBackground, .playFullScreen, .toggleVideoPause, .seekVideo,
             .setVideoPosition, .stopVideo, .showAudienceOutput, .showKeyOutput, .showStageOutput, .openService, .newService, .newServiceFromTemplate, .openLaunchService:
            return true
        default: return isServiceLoading && dropsServiceLoad(command)
        }
    }

    /// Stops a resume for good, before the operator's command applies: its background and video never apply, nothing more is restored, and
    /// positions are recorded again.
    private func stopResume() {
        let choices = resumeChoices
        (isResuming, resumeChoices) = (false, (nil, nil))
        if let choice = choices.background { backgroundChoices.cancel(choice) }
        if let choice = choices.video { fullScreenChoices.cancel(choice) }
        diagnostics.record(DiagnosticEvent(name: "resumeDropped"), .app)
        releaseRecord()
    }

    /// Records positions again, from what is on air now.
    private func releaseRecord() {
        holdsRecord = false
        recordPosition()
    }

    /// Runs file work on `fileQueue`, off the main actor (ADR 0012, rule 3), and passes its result to `apply` on the main actor, in request order.
    private func readFiles<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value, then apply: @escaping @MainActor @Sendable (Result<Value, any Error>) -> Void) {
        fileQueue.async {
            let result = Result { try work() }
            DispatchQueue.main.async { apply(result) }
        }
    }

    /// Runs a write on `fileQueue` with the library folder chosen last, like `readFiles`, and passes its value to `apply` on the main actor once written;
    /// a failure is counted and reported in `alert` with the localized title and the library's message, or `message`. `waiting` writes before returning.
    /// A `SaveConflict` is reported by `savedElsewhere`, then `savedCopy` runs. Another failure runs `failed`; with `auto`, an autosave's, it is told by
    /// `autosaveFailed` instead.
    private func write<Value: Sendable>(_ title: String, message: String? = nil, waiting: Bool = false, auto: Bool = false, _ work: @escaping @Sendable (URL) throws -> Value,
                                        savedCopy: (@MainActor @Sendable () -> Void)? = nil, failed: (@MainActor @Sendable () -> Void)? = nil,
                                        then apply: @escaping @MainActor @Sendable (Value) -> Void) {
        let folder = chosenFolder
        let finish: @MainActor @Sendable (Result<Value, any Error>) -> Void = { [weak self] written in
            guard let self else { return }
            do {
                apply(try written.get())
                if auto { self.autosaveFailures[title] = nil }
            } catch let conflict as SaveConflict {
                // Not counted as a failed write: the operator's version is on disk, in the copy, so quitting or replacing the service goes ahead.
                self.savedElsewhere(conflict)
                savedCopy?()
            } catch {
                self.writeFailures += 1
                failed?()
                auto ? self.autosaveFailed(title, message ?? Strings.libraryMessage(for: error), error) : self.fail(english: title, message ?? Strings.libraryMessage(for: error), error)
            }
        }
        // No job on `fileQueue` waits for the main thread, so waiting for it cannot deadlock.
        if waiting { return finish(fileQueue.sync { Result { try work(folder.withLock { $0 }) } }) }
        readFiles({ try work(folder.withLock { $0 }) }, then: finish)
    }

    /// Tells the operator a save kept a file changed outside the app and wrote their version beside it, journals the kind of item, and lists the copy.
    /// While an item is in conflict its copy holds the app's latest version (ADR 0013, section 2): a save that finds the conflict is followed by
    /// one more, to the same copy, when the item was edited after that save was asked for (`savedCopy`); after that, its edits and saves are
    /// refused until it is resolved. A conflict already listed is told once.
    private func savedElsewhere(_ conflict: SaveConflict) {
        guard conflicts[conflict.id] != conflict else { return }
        diagnostics.record(DiagnosticEvent(name: "saveConflict", kind: ConflictKind(conflict).journal), .library)
        conflicts[conflict.id] = conflict
        // Over Live, another alert showing is never replaced; the conflict is listed in Prepare.
        guard !isOnAir || alert == nil else { return openLibraryIndex() }
        alert = AppAlert(title: Strings.text(ConflictKind(conflict).title), message: String(format: Strings.text("The file was not overwritten. Your version was saved in the same folder as “%@”."),
                                                                     conflict.copy.lastPathComponent))
        openLibraryIndex()
    }

    /// Tells the operator a Save of item `id` in conflict is paused, also in Live, where the conflict view is not shown: their version is in its copy.
    private func savePaused(_ id: UUID) {
        guard let conflict = conflicts[id] else { return }
        alert = AppAlert(title: Strings.text("Saving is paused until you resolve the conflict in Prepare."),
                         message: String(format: Strings.text("The file was not overwritten. Your version was saved in the same folder as “%@”."), conflict.copy.lastPathComponent))
    }

    /// Resolves the conflict of item `id` on `fileQueue`, after the saves asked for before it, then journals the choice and the kind of item, never a
    /// title or path, and lists the library again. Keeping the version on disk, alone or with the copy, reopens the open service or song from its
    /// file, which records its bytes again, or, with the file gone, starts a new service or prepares the sample song; so it is refused for the
    /// service on air (`waitsForOffAir`). Reopening assumes the item was not edited after its conflict: the conflict view blocks editing it.
    private func resolveConflict(_ id: UUID, _ choice: ConflictChoice) {
        guard let conflict = conflicts[id] else { return }
        guard choice == .keepMine || !waitsForOffAir(id) else { return alert = AppAlert(title: Strings.text("Resolve this conflict after the service is off air."), message: "") }
        let check = saveCheck, trash = trash, discarded = discarded, format = Strings.text("%@ (copy)")
        saveInOrder { [weak self] in
            self?.write("The conflict could not be resolved.", { folder -> (Bool, ConflictVersions.Version?) in
                // The version kept at the item's id: the copy's with Keep My Version, read before it goes, else the file's when it holds the item.
                let mine = choice == .keepMine ? ConflictVersions.read(conflict.copy, conflict).version : nil
                let onDisk = try Library.open(folder).resolve(conflict, choice, title: { String(format: format, $0) }, checking: check, trash: trash, discarded: discarded)
                return (onDisk, mine ?? (onDisk ? ConflictVersions.read(conflict.file, conflict).version : nil))
            }) { [weak self] onDisk, kept in
                guard let self else { return }
                let name = onDisk || choice == .keepBoth ? choice.rawValue : choice == .keepMine ? "restoreMine" : "discardMine"
                self.diagnostics.record(DiagnosticEvent(name: "conflictResolved", kind: ConflictKind(conflict).journal, activity: name), .library)
                self.conflicts[id] = nil
                // The open service, prepared song and program show the version kept. Keep Version on Disk and Keep Both reopen the item from its
                // file, which records its bytes, or start anew when Keep Version on Disk leaves no file; Keep Both with no file holding the item keeps
                // what is open beside the new item. Keep My Version shows the copy's version, which a reopened item no longer holds.
                let reopens = choice != .keepMine && (onDisk || choice == .keepDisk), mine = choice == .keepMine ? kept : nil
                if self.program.plan.id == id, reopens || mine.map({ $0 != .plan(self.program.plan) }) == true {
                    // Gone on air since asked: the service on air stays, still recorded in conflict, so a save of it writes a copy, never over the files.
                    if self.isOnAir {
                        self.alert = AppAlert(title: Strings.text("Open the service again once it is off air to see the version kept."), message: "")
                        if mine != nil { self.showsReplacedService = true }
                    }
                    else if case .plan(let plan)? = mine { self.loadService { _ in (plan, conflict.file, nil) } }
                    else { self.perform(onDisk ? .openService(conflict.file) : .newService) }
                }
                if reopens, self.song.id == id, self.openSongFile != nil { self.perform(onDisk ? .openLibrarySong(conflict.file) : .loadSong(SampleSong.song)) }
                if case .song(let song)? = mine, self.song.id == id, self.song != song { self.load(song) }
                if let kept { self.reloadKept(kept) }
                self.openLibraryIndex()
            }
        }
    }

    /// Puts the version kept of a song or presentation of the service into the program, so its editor shows it.
    private func reloadKept(_ kept: ConflictVersions.Version) {
        var (songs, decks) = (program.songs, program.presentations)
        switch kept {
        case .song(let song) where songs[song.id] != nil: songs[song.id] = song
        case .presentation(let deck) where decks[deck.id] != nil: decks[deck.id] = deck
        default: return
        }
        guard songs != program.songs || decks != program.presentations else { return }
        // A change to the live plan never changes the slide on air (ADR 0013, section 3): on air, the service keeps its version until reopened.
        guard !isOnAir else { return alert = AppAlert(title: Strings.text("Open the service again once it is off air to see the version kept."), message: "") }
        rebuildProgram(songs: songs, presentations: decks)
    }

    /// Tells the operator a change of an item in conflict, asked for before its conflict was found and applied after, was not made: only the
    /// version in its copy is kept (ADR 0013, section 2).
    private func changeRefused() { alert = AppAlert(title: Strings.text("Resolve the conflict in Prepare before you change this item."), message: "") }

    /// Reads both versions of a conflict for `compareConflict`.
    private func compareConflict(_ id: UUID) {
        compareLoads += 1
        let load = compareLoads
        guard let conflict = conflicts[id] else { return conflictVersions = nil }
        readInOrder({ ConflictVersions(conflict) }) { [weak self] read in
            guard let self, load == self.compareLoads, self.conflicts[id] == conflict else { return }
            self.conflictVersions = try? read.get()
        }
    }

    /// Records the bytes of item `id` the operator opened from a library file once the read is applied, on `fileQueue` before any later save;
    /// `SaveCheck` keeps the record of a save that ran between the read and here.
    private func opened(_ file: URL, _ read: FileRead, id: UUID) { fileQueue.async { [saveCheck] in saveCheck.record(read, of: file, id: id) } }

    /// Reads a plan file with its bytes, for `loadService`.
    private nonisolated static func readPlan(_ url: URL, _ check: SaveCheck) throws -> (Plan, URL?, FileRead?) {
        let read = try check.read(from: url)
        return (try Plan.decode(from: read.data), url, read)
    }

    /// Runs `then` once the changes asked for before it on `fileQueue`, such as an import or an add, are applied, so a save writes them too (S1c).
    private func afterPendingChanges(_ then: @escaping @MainActor @Sendable () -> Void) { readFiles({}) { _ in then() } }

    /// Library reads and saves run as steps, in request order, each once the one before it is applied, so a read sees every save asked for before
    /// it and a save every read asked for before it (S1c); a first step starts at once.
    private var fileSteps: [(@escaping @MainActor @Sendable () -> Void) -> Void] = []
    private(set) var isRunningFileStep = false

    private func fileStep(_ step: @escaping (@escaping @MainActor @Sendable () -> Void) -> Void) {
        fileSteps.append(step)
        if !isRunningFileStep { nextFileStep() }
    }

    private func nextFileStep() {
        isRunningFileStep = !fileSteps.isEmpty
        if isRunningFileStep { fileSteps.removeFirst()({ [weak self] in self?.nextFileStep() }) }
    }

    /// Reads library files like `readFiles`, as a step.
    private func readInOrder<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value, then apply: @escaping @MainActor @Sendable (Result<Value, any Error>) -> Void) {
        fileStep { [weak self] done in self?.readFiles(work) { apply($0); done() } }
    }

    /// Runs a save as a step once the other changes asked for before it are applied (`afterPendingChanges`); the next step starts once it is written.
    private func saveInOrder(_ save: @escaping @MainActor @Sendable () -> Void) {
        fileStep { [weak self] done in self?.afterPendingChanges { save(); self?.readFiles({}) { _ in done() } } }
    }

    /// Saves the song asked for with `write`: the current one while it has its id, else that one; marked open only when written and still prepared.
    /// `auto` is autosave's, tried again after a failure (`retrySong`).
    private func saveSong(_ requested: Song, auto: Bool = false) {
        let song = song.id == requested.id ? song : requested, index = index, check = saveCheck, draft = draftFile(song.id)
        write(AutosaveWrite.song, auto: auto, { folder in
            let indexed = index.flatMap { $0.library.folder == folder ? $0 : nil }
            let url = try indexed?.save(song, checking: check) ?? Library.open(folder).save(song, checking: check)
            // Its draft, written by a step before this one (`keepDraft`), holds an older version.
            if let draft { try? FileManager.default.removeItem(at: draft) }
            return (url, indexed != nil)
        }, savedCopy: { [weak self] in
            // Edits made while this save ran go into the copy too (`savedElsewhere`).
            if let self, self.song.id == song.id, self.song != song { self.saveSong(self.song) }
        }, failed: { [weak self] in if auto { self?.retrySong(song) } }) { [weak self] url, indexed in
            guard let self else { return }
            self.diagnostics.record(DiagnosticEvent(name: "songSaved", item: song.id.uuidString.lowercased()), .library)
            if self.song == song { self.openSongFile = url }
            if self.song.id == song.id { self.storedSong = song }
            // A newer version of the song may be a draft, so the mark stays until that one is saved.
            if self.draftSong?.id == song.id, self.song == song || self.song.id != song.id { self.draftSong = nil }
            indexed && index === self.index ? self.showLibrary(problems: true) : self.openLibraryIndex()
        }
    }

    /// Waits `autosaveDelay` after an edit, each edit starting the wait again, then autosaves; the wait doubles with each autosave failed in a row, up to 32 times.
    private func scheduleAutosave() {
        guard let autosaveDelay else { return }
        autosaveTimer?.invalidate()
        let timer = Timer(timeInterval: autosaveDelay * Double(1 << min(autosaveFailures.values.max() ?? 0, 5)), repeats: false) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.autosave(retrying: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
        autosaveTimer = timer
    }

    /// Saves now what autosave waits to save, with the saves of Save (ADR 0013, section 2): the song edited and the changed service. An item in
    /// conflict, or the service Keep My Version replaced, is skipped without an alert; a song that does not validate is written to `drafts`, not
    /// to the library (`keepDraft`). It never waits on the main thread (R4-001). Whether the service's write was asked for.
    /// Only the timer, `retrying`, tries again a write whose autosave is failing; leaving the song or quitting skips it, so it never blocks quitting:
    /// the song goes to its draft instead, and the question asks about the service.
    @discardableResult func autosave(retrying: Bool = false) -> Bool {
        guard autosaveDelay != nil else { return false }
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        let failing = { (write: String) in !retrying && self.autosaveFailures[write] != nil }
        if let edited = unsavedSong, conflicts[edited.id] == nil {
            if (try? edited.validate()) != nil, !failing(AutosaveWrite.song) { saveInOrder { [weak self] in self?.saveSong(edited, auto: true) } }
            else if !failing(AutosaveWrite.draft) { keepDraft(edited) }
        }
        unsavedSong = nil
        // While the question is open, or once it was answered and another service is being read, the answer decides (`mayReplaceService`).
        guard hasUnsavedServiceChanges, !asksAboutService, !discardsService, !isServiceLoading, !failing(AutosaveWrite.service), conflicts[program.plan.id] == nil, !showsReplacedService
        else { return false }
        saveInOrder { [weak self, requested = program.plan] in self?.writeService(requested, auto: true) }
        return true
    }

    /// Autosaves again after the question was cancelled or quitting was: what is unsaved waits for the next pause. A Don't Save already
    /// answered still holds for the service until it is edited again (owner's rule).
    func resumeAutosave() {
        if hasUnsavedServiceChanges || unsavedSong != nil { scheduleAutosave() }
    }

    /// An autosave write that failed (R4-002): journaled every time, but told once per run of failures, so no alert sheet repeats over Live, and
    /// tried again quietly after a longer wait.
    private func autosaveFailed(_ title: String, _ message: String, _ error: any Error) {
        let failures = (autosaveFailures[title] ?? 0) + 1
        autosaveFailures[title] = failures
        if failures == 1 { fail(english: title, message, error) } else { diagnostics.failed(title, error, .library) }
        scheduleAutosave()
    }

    /// Autosaves the prepared song again at the next try after its autosave failed, unless an edit since already waits.
    private func retrySong(_ song: Song) { if unsavedSong == nil, self.song.id == song.id { unsavedSong = self.song } }

    /// The draft file of a song in `drafts`.
    private func draftFile(_ id: UUID) -> URL? { drafts?.appendingPathComponent("\(id.uuidString.lowercased()).song.json") }

    /// Writes a song that does not validate to its draft file as a step, like saves, so quitting waits for it and only a later save removes it;
    /// a failure is an autosave's.
    private func keepDraft(_ song: Song) {
        let file = draftFile(song.id)
        saveInOrder { [weak self] in
            self?.write(AutosaveWrite.draft, auto: true, { _ in
                guard let file else { throw CocoaError(.fileNoSuchFile) }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try song.encoded().write(to: file, options: .atomic)
            }, failed: { [weak self] in self?.drafted(song, kept: false) }) { [weak self] _ in self?.drafted(song, kept: true) }
        }
    }

    /// Marks the prepared song as kept as a draft or not, once its draft is written or failed, while it is still that version.
    private func drafted(_ song: Song, kept: Bool) {
        // A valid song kept as a draft because its saves fail is not marked: the line is about a song that does not validate.
        if self.song == song, (try? song.validate()) == nil { draftSong = (song.id, kept) }
        if !kept { retrySong(song) }
    }

    /// Saves the service with `write`, marking it saved only when written and unchanged since. `waiting` is for the question before the service is
    /// replaced, as the save there was before: it waits for this one atomic write, so a failed save refuses the replacement (S1c).
    /// Without it, the save runs with `saveInOrder`, then writes the plan like `saveSong`.
    func saveService(waiting: Bool = false) {
        guard conflicts[program.plan.id] == nil else { return savePaused(program.plan.id) }
        guard !showsReplacedService else { return alert = AppAlert(title: Strings.text("Open the service again once it is off air to see the version kept."), message: "") }
        guard waiting else { return saveInOrder { [weak self, requested = program.plan] in self?.writeService(requested) } }
        writeService(program.plan, waiting: true)
    }

    private func writeService(_ requested: Plan, waiting: Bool = false, auto: Bool = false) {
        let plan = program.plan.id == requested.id ? program.plan : requested, check = saveCheck
        write(AutosaveWrite.service, waiting: waiting, auto: auto, { try Library.open($0).save(plan, checking: check) }, savedCopy: { [weak self] in
            guard let self else { return }
            // Edits made while this save ran go into the copy too (`savedElsewhere`); reopening the service clears the unsaved mark first.
            if self.program.plan == plan { self.hasUnsavedServiceChanges = false } else if self.program.plan.id == plan.id, self.hasUnsavedServiceChanges { self.writeService(self.program.plan) }
        }) { [weak self] file in
            guard let self else { return }
            self.diagnostics.record(DiagnosticEvent(name: "serviceSaved", item: plan.id.uuidString.lowercased()), .library)
            self.loadPlans()
            guard self.program.plan == plan else { return }
            (self.serviceFile, self.hasUnsavedServiceChanges) = (file, false)
        }
    }

    /// Calls `done` on the main actor once every file job asked for so far has run and been applied: false when a write among them failed.
    /// Quitting waits for it, so a write asked for just before is on disk, or its alert shows, before the app ends.
    func finishWrites(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        let failures = writeFailures
        fileStep { [weak self] next in
            self?.afterPendingChanges { [weak self] in
                // One more turn, for a write that the result of an earlier job queued outside the steps.
                guard let self else { return done(true) }
                self.readFiles({}) { [weak self] _ in done((self?.writeFailures ?? failures) == failures); next() }
            }
        }
    }

    /// Reads a plan and its file with `read` and resolves it against the library, both off the main actor, then makes it the service;
    /// `unsaved` marks it as new work. A plan that cannot be read is reported in `alert`, and a result older than the newest service request is dropped.
    /// `read` gets the library folder chosen last, like writes, and the index is used only when it is that folder's (S1f).
    /// `onResumeLoaded` is told whether the service opened, and a plan that cannot be read is then not an alert.
    private func loadService(unsaved: Bool = false, onResumeLoaded: (@MainActor @Sendable (Bool) -> Void)? = nil, _ read: @escaping @Sendable (URL) throws -> (Plan, URL?, FileRead?)) {
        serviceLoads += 1
        let load = serviceLoads, chosen = chosenFolder, index = index, check = saveCheck
        isServiceLoading = true
        readInOrder({ () throws -> (Plan, URL?, FileRead?, Result<[ResolvedPlanItem], any Error>, [(URL, FileRead, UUID)]) in
            let folder = chosen.withLock { $0 }
            let (plan, file, data) = try read(folder)
            let index = index?.library.folder == folder ? index : nil
            let resolved = Result { Library.exists(at: folder) ? try Library.open(folder).resolve(plan, index: index).items : [] }
            // The bytes of the file each song and presentation was found in, so watching reloads it only from that file (ADR 0007, rule 6).
            let items = ((try? resolved.get()) ?? []).compactMap { $0.song.map { ($0.url, $0.song.id) } ?? $0.presentation.map { ($0.url, $0.presentation.id) } }
            return (plan, file, data, resolved, items.compactMap { url, id in (try? check.read(from: url)).map { (url, $0, id) } })
        }) { [weak self] read in
            guard let self, load == self.serviceLoads else { return }
            self.isServiceLoading = false
            switch read {
            case .failure(let error):
                guard let onResumeLoaded else { return self.fail(english: "The service could not be opened.", Strings.text("This file is not a valid service file."), error) }
                self.diagnostics.failed("The service could not be opened.", error, .library); onResumeLoaded(false)
            case .success(let (plan, file, data, resolved, items)):
                if let file, let data { self.opened(file, data, id: plan.id) }
                let reads = items.filter { self.conflicts[$0.2] == nil }
                self.fileQueue.async { reads.forEach { check.recordUnknown($0.1, of: $0.0, id: $0.2) } }
                self.startService(plan, file: file, resolved: resolved)
                if unsaved { self.hasUnsavedServiceChanges = true }
                onResumeLoaded?(true)
            }
        }
    }

    /// Resume Service (ADR 0013, section 1): reads the recorded service file again and resolves it like Open Service, then restores the background and
    /// the full-screen video, paused at its position, before the slide and the outputs; what no longer resolves stays off air and is listed in `resumeProblems`.
    /// A file that now holds another plan is not resumed. An operator's command that `stopsResume` ends it, journaled, without a list.
    private func resumeService() {
        guard let position = resumeOffer else { return }
        (resumeOffer, isResuming) = (nil, true)
        guard let file = position.serviceFile.map(URL.init(fileURLWithPath:)) else { return finishResume([.serviceFile]) }
        loadService(onResumeLoaded: { [weak self] opened in
            guard let self, self.isResuming else { return }
            guard opened else { return self.finishResume([.serviceFile]) }
            self.setBackground(Background(position.background)) { [weak self] backgroundFailed in
                guard let self, self.isResuming else { return }
                guard let video = position.video else { return self.restoreSlide(position, backgroundFailed: backgroundFailed, videoFailed: false) }
                self.playFullScreen(URL(fileURLWithPath: video.path), pausedAt: video.seconds) { [weak self] in
                    self?.restoreSlide(position, backgroundFailed: backgroundFailed, videoFailed: $0)
                }
                if self.isResuming { self.resumeChoices.video = self.fullScreenChoices.latest }
            }
            if self.isResuming { self.resumeChoices.background = self.backgroundChoices.latest }
        }) { [saveCheck] _ in
            let read = try Self.readPlan(file, saveCheck)
            guard read.0.id == position.plan else { throw CocoaError(.fileReadCorruptFile) }
            return read
        }
    }

    /// Puts the recorded slide back on air, cleared if it was, and shows the recorded outputs whose display is chosen, once the media is prepared.
    /// Media is listed only when the recorded choice itself failed. A recorded item always has a slide.
    private func restoreSlide(_ position: LivePosition, backgroundFailed: Bool, videoFailed: Bool) {
        guard isResuming else { return }
        var problems: [ResumeProblem] = []
        if backgroundFailed, let file = position.background.file { problems.append(.background(file)) }
        if videoFailed, let video = position.video { problems.append(.video(video.path)) }
        let item = program.plan.items.firstIndex { $0.id == position.item }, range = item.map(program.range(of:)) ?? 0..<0
        if let slide = position.slide, (0..<range.count).contains(slide) { (programIndex, isCleared) = (range.lowerBound + slide, position.cleared); syncLiveIndex() }
        else if position.item != nil { problems.append(item == nil ? .item : .slide) }
        let shows: [OutputRole: AppCommand] = [.audience: .showAudienceOutput(true), .key: .showKeyOutput(true), .stage: .showStageOutput(true)]
        // The outputs are the resume's own last step, so showing them does not stop it.
        (isResuming, resumeChoices) = (false, (nil, nil))
        position.outputs.compactMap { shows[$0] }.forEach(perform)
        let shown = zip([OutputRole.audience, .key, .stage], outputsShown).filter(\.1).map(\.0)
        finishResume(problems + position.outputs.filter { !shown.contains($0) }.map(ResumeProblem.output))
    }

    /// Ends a resume with what it could not restore, journaled by kind only, and records positions again.
    private func finishResume(_ problems: [ResumeProblem]) {
        let kinds = Dictionary(grouping: problems) { Mirror(reflecting: $0).children.first?.label ?? "\($0)" }.map { kind, list in "\(kind)=\(list.count)" }.sorted()
        diagnostics.record(DiagnosticEvent(name: "resumed", activity: kinds.joined(separator: " ")), .app)
        (isResuming, resumeProblems) = (false, problems)
        releaseRecord()
    }

    /// Makes a plan the service with the songs and presentations the library holds, nothing on air, and reports each item whose song, arrangement or presentation is missing.
    private func startService(_ plan: Plan, file: URL?, resolved resolution: Result<[ResolvedPlanItem], any Error>) {
        var resolved: [ResolvedPlanItem] = []
        library("The service could not be opened.") { resolved = try resolution.get() }
        diagnostics.record(DiagnosticEvent(name: "serviceOpened", item: plan.id.uuidString.lowercased()), .library)
        perform(.openPlan(plan, songs: resolved.compactMap { $0.song?.song }, presentations: resolved.compactMap { $0.presentation?.presentation }))
        (serviceFile, hasUnsavedServiceChanges, showsReplacedService, discardsService) = (file, false, false, false)
        let lines = resolved.filter { $0.problem != nil }.map { item in
            String(format: Strings.text(item.song == nil ? "“%@” is not in the library." : "“%@” uses an arrangement its song does not have."),
                   item.item.title ?? item.song?.song.title ?? item.item.id)
        }
        if !lines.isEmpty { alert = AppAlert(title: Strings.text("Some items of the service could not be found."), message: lines.joined(separator: "\n")) }
    }

    /// Rebuilds the program for an edited plan and marks the service as changed; every edit of the plan goes through here.
    private func planChanged(_ plan: Plan, songs: [UUID: Song]? = nil, presentations: [UUID: Presentation]? = nil) {
        rebuildProgram(plan: plan, songs: songs, presentations: presentations)
        if !hasUnsavedServiceChanges { hasUnsavedServiceChanges = true }
        discardsService = false
        scheduleAutosave()
    }

    /// Reads a song file off the main actor and adds it like `add`, then, given `after` and `.end`, moves it from the end to just after the plan item
    /// with that id, or leaves it at the end when that item is gone; a file that cannot be read is reported in `alert`.
    func addToService(_ url: URL, position: ServicePosition, after: String? = nil) {
        readInOrder({ try Song.decode(from: Data(contentsOf: url)) }) { [weak self] read in
            guard let self else { return }
            let song: Song
            do { song = try read.get() } catch { return self.fail(english: "The song could not be opened.", Strings.text("This file could not be read."), error) }
            let count = self.program.plan.items.count
            self.add(PlanItem(id: UUID().uuidString.lowercased(), kind: .song, title: song.title, song: song.id), position, songs: [song.id: song])
            guard let after, position == .end, self.program.plan.items.count == count + 1, let item = self.program.plan.items.firstIndex(where: { $0.id == after }) else { return }
            // Not through `perform`: this move is part of the add, so it never drops a service load asked for after it.
            self.performService(.movePlanItem(from: count, to: item + 1))
        }
    }

    /// Adds a song or presentation item to the plan after the live item (first when nothing is on air) or at the end, keeping the live slide and the preview.
    private func add(_ item: PlanItem, _ position: ServicePosition, songs: [UUID: Song] = [:], presentations: [UUID: Presentation] = [:]) {
        guard conflicts[program.plan.id] == nil else { return changeRefused() }
        var plan = program.plan
        let index = position == .end ? plan.items.count : liveItem.map { $0 + 1 } ?? 0
        plan.items.insert(item, at: index)
        if let preview = previewItem, preview >= index { previewItem = preview + 1 }
        planChanged(plan, songs: program.songs.merging(songs) { old, _ in old }, presentations: program.presentations.merging(presentations) { old, _ in old })
    }

    /// Rebuilds the program keeping the live slide on its item: on `liveIndex` when the item shows the prepared slides, else at its place, clamped.
    private func rebuildProgram(plan: Plan? = nil, songs: [UUID: Song]? = nil, presentations: [UUID: Presentation]? = nil) {
        let item = liveItem, offset = item.map { programIndex - program.range(of: $0).lowerBound } ?? 0, previous = cuePosition
        program = Program(plan: plan ?? program.plan, songs: songs ?? program.songs, presentations: presentations ?? program.presentations, mode: repetitionMode)
        if let item {
            let range = program.range(of: item)
            let prepared = liveIndex >= 0 && program.slides[range].map(\.slide) == slides
            let index = range.isEmpty ? min(programIndex, program.slides.count - 1) : range.lowerBound + min(prepared ? liveIndex : offset, range.count - 1)
            if index != programIndex { programIndex = index }
        }
        syncLiveIndex()
        // An edit never enters another item: a moved live item is put back on its slides by the caller.
        if cuePosition?.item == previous?.item { applyBackgroundCue(from: previous) }
    }

    /// Puts the edited prepared song into the program when the plan holds it, and autosaves it after the wait.
    private func preparedSongChanged() {
        if program.songs[song.id] != nil { rebuildProgram(songs: program.songs.merging([song.id: song]) { $1 }) }
        unsavedSong = song
        scheduleAutosave()
    }

    /// Points `liveIndex` at the live slide within the prepared song when the live item shows exactly its slides, else -1, and moves the window
    /// of cue images; every change of the program or of the live item goes through here.
    private func syncLiveIndex() {
        let range = liveItem.map { program.range(of: $0) } ?? 0..<0
        let index = !range.isEmpty && program.slides[range].map(\.slide) == slides ? programIndex - range.lowerBound : -1
        if index != liveIndex { liveIndex = index }
        prepareCueImages()
    }

    /// Validates a background and publishes it; invalid ones change nothing. An image is decoded, and a video checked, off the main actor
    /// (ADR 0012, rule 3), unless it is a cue image decoded ahead; each applies in the order of `Choices`, so the last valid choice wins.
    /// A video prepares once checked and is published once ready, in the same order: a newer choice still checked holds it, one applied drops it.
    /// `settled` runs once the choice is shown or dropped (false), or failed (true).
    private func setBackground(_ new: Background, settled: ((Bool) -> Void)? = nil) {
        let choice = backgroundChoices.make(settled: settled)
        switch new {
        case .none: apply(choice, new, image: nil)
        case .color(let hex): if let color = KeyColor(hex: hex) { apply(choice, .color(color.hex), image: nil) } else { backgroundChoices.fail(choice) }
        case .image(let url):
            guard new != background else { return apply(choice, new, image: backgroundImage) }
            if let image = cueImages[url] { return apply(choice, new, image: image) }
            decodeImage(url) { [weak self] image in if let image { self?.apply(choice, new, image: image) } else { self?.backgroundChoices.fail(choice) } }
        case .video(let url):
            guard new != background else { return apply(choice, new, image: nil) }
            Task { [weak self] in
                let playable = await BackgroundVideo.isPlayableVideo(at: url)
                if playable { self?.prepareVideo(url, choice) } else { self?.backgroundChoices.fail(choice) }
            }
        }
    }

    /// Applies a valid background choice in its order, publishing the background if it changed.
    private func apply(_ choice: Int, _ new: Background, image: CGImage?) {
        backgroundChoices.succeed(choice) { [weak self] applies in if applies, let self, new != self.background { self.show(new, image: image, video: nil) } }
    }

    /// Prepares a checked video, then shows it in the order of the choices or stops it once dropped; the video on air, chosen again, is kept.
    private func prepareVideo(_ url: URL, _ choice: Int) {
        guard background != .video(url) else { return backgroundChoices.succeed(choice) { _ in } }
        let video = BackgroundVideo(url: url)
        video.prepare { [weak self] ready in
            guard ready else { video.stop(); self?.backgroundChoices.fail(choice); return }
            self?.backgroundChoices.succeed(choice) { [weak self] applies in applies ? self?.show(.video(url), image: nil, video: video) : video.stop() }
        }
    }

    /// Publishes a prepared background, stopping the video it replaces and starting its own.
    private func show(_ new: Background, image: CGImage?, video: BackgroundVideo?) {
        backgroundVideo?.stop()
        (backgroundImage, backgroundVideo) = (image, video)
        // A background chosen during a full-screen video waits for it to end.
        if fullScreenPlayer == nil { video?.start() }
        background = new
        recordPosition()
    }

    /// The background a media file of the library shows as: the image, or the video muted and looping.
    public func background(for file: MediaFile) -> Background {
        let url = libraryFolder.appendingPathComponent(file.path)
        return file.kind == .image ? .image(url) : .video(url)
    }

    /// Whether a media file is the background on the outputs.
    public func isOnAir(_ file: MediaFile) -> Bool { background == background(for: file) }

    // MARK: Background cues (ADR 0008)

    /// Where the live slide is, as background cues see it; nil when nothing is on air.
    var cuePosition: ProgramPosition? { program.cuePosition(at: programIndex) }

    /// Puts the song or part background on air when the program moved from `previous` into it, through `setBackground`,
    /// which keeps the same media playing. An image shows once decoded off the main thread, a missing file shows nothing; no cue fires while
    /// a full-screen video is checked, prepares or plays.
    private func applyBackgroundCue(from previous: ProgramPosition?) {
        guard fullScreenPlayer == nil, !fullScreenChoices.isChecking, let current = cuePosition,
              let cue = backgroundCue(previous: previous, current: current), let background = Background(cue: cue, library: libraryFolder) else { return }
        setBackground(background)
    }

    /// Moves the window of cue images to the live item and the next one (S1d): releases the images that left it and decodes, one job each,
    /// those in it that are not decoded, being decoded or failed.
    private func prepareCueImages() {
        let live = cuePosition.flatMap { $0.partBackground ?? $0.songBackground }
        let files = program.cueImageFiles(of: [liveItem, nextItem].compactMap { $0 }, first: live, library: libraryFolder), window = Set(files)
        cueWindow = window
        let wanted = window.union(decodingImages.filter { !$0.value.isEmpty }.keys)
        wantedCueImages.withLock { $0 = wanted }
        if cueImages.keys.contains(where: { !cueWindow.contains($0) }) { cueImages = cueImages.filter { cueWindow.contains($0.key) } }
        failedCueImages.formIntersection(cueWindow)
        for url in files where cueImages[url] == nil && !failedCueImages.contains(url) { decodeImage(url) }
    }

    /// Decodes an image on `fileQueue`, or joins the decode of it already running, and passes it to `then`, nil when it cannot be read;
    /// an image of the window is kept, or marked failed. A decode ahead, without `then`, is skipped when its file left the window before its
    /// turn and nothing joined it, so a stale one never delays the live cue's; a caller that joins it keeps it at its turn. A caller that joins
    /// after the skip, or the window that took the file back, decodes it again.
    private func decodeImage(_ url: URL, then: ((CGImage?) -> Void)? = nil) {
        guard decodingImages[url] == nil else {
            if let then { decodingImages[url]?.append(then); wantedCueImages.withLock { _ = $0.insert(url) } }
            return
        }
        decodingImages[url] = then.map { [$0] } ?? []
        let wanted = then == nil ? wantedCueImages : nil
        readFiles({ () -> (skipped: Bool, image: CGImage?) in
            guard wanted?.withLock({ $0.contains(url) }) ?? true else { return (true, nil) }
            return (false, BackgroundImageLoader.image(at: url))
        }) { [weak self] read in
            guard let self, let waiting = self.decodingImages.removeValue(forKey: url) else { return }
            let (skipped, image) = (try? read.get()) ?? (false, nil)
            if !self.cueWindow.contains(url) { self.wantedCueImages.withLock { _ = $0.remove(url) } }
            if skipped {
                if waiting.isEmpty, self.cueWindow.contains(url) { self.decodeImage(url) }
                return waiting.forEach { self.decodeImage(url, then: $0) }
            }
            if self.cueWindow.contains(url) { if let image { self.cueImages[url] = image } else { self.failedCueImages.insert(url) } }
            waiting.forEach { $0(image) }
        }
    }

    /// Decodes ahead again the cue images that failed, once the library folder changed or media was imported.
    private func retryCueImages() {
        failedCueImages = []
        prepareCueImages()
    }

    /// Whether a command ends the full-screen video: Clear All, Clear Background, and a move to another slide.
    private func endsFullScreenVideo(_ command: AppCommand) -> Bool {
        switch command {
        case .clearAll, .clearBackground: return true
        case .nextSlide: return program.slides.indices.contains(programIndex + 1)
        case .previousSlide: return program.slides.indices.contains(programIndex - 1)
        case .goToSlide(let index): return program.slides.indices.contains(index)
        default: return false
        }
    }

    /// Checks a video off the main actor, then prepares it and plays it in place of any other, with the background paused;
    /// a file that is not a playable video changes nothing. With `pausedAt`, it shows paused at that position instead; `settled` runs as `setBackground`'s.
    private func playFullScreen(_ url: URL, pausedAt seconds: Double? = nil, settled: ((Bool) -> Void)? = nil) {
        let choice = fullScreenChoices.make(settled: settled)
        Task { [weak self] in
            let playable = await BackgroundVideo.isPlayableVideo(at: url)
            if playable { self?.prepareFullScreen(url, choice, seconds) } else { self?.fullScreenChoices.fail(choice) }
        }
    }

    /// Prepares a checked full-screen video, then plays it in the order of the choices or stops it once dropped; the video playing, chosen again, is kept
    /// as it is, playing or paused, whatever `seconds` says (a resume never finds one playing).
    private func prepareFullScreen(_ url: URL, _ choice: Int, _ seconds: Double?) {
        guard fullScreenPlayer?.url != url else { return fullScreenChoices.succeed(choice) { _ in } }
        let video = FullScreenVideo(url: url, audioOutputDeviceUID: settings?.audioOutputDeviceUID)
        video.prepare { [weak self] ready in
            guard ready else { video.stop(); self?.fullScreenChoices.fail(choice); return }
            self?.fullScreenChoices.succeed(choice, self?.play(video, url, pausedAt: seconds) ?? { _ in video.stop() })
        }
    }

    /// What to do with a prepared full-screen video once its choice is settled: play it, or show it paused at `seconds`, in place of any other, with the background paused, or stop it.
    private func play(_ video: FullScreenVideo, _ url: URL, pausedAt seconds: Double? = nil) -> (Bool) -> Void {
        { [weak self] applies in
            guard let self, applies else { return video.stop() }
            self.fullScreenPlayer?.stop()
            self.fullScreenPlayer = video
            self.backgroundVideo?.player.pause()
            (self.videoClock.elapsed, self.videoClock.duration) = (min(max(seconds ?? 0, 0), video.duration), video.duration)
            video.onTime = { [weak self] in self?.videoClock.elapsed = $0 }
            video.onEnd = { [weak self, weak video] in if let video, self?.fullScreenPlayer === video { self?.endFullScreen() } }
            video.start(playing: seconds == nil)
            if let seconds { video.seek(to: seconds) }
            if self.isVideoPaused != (seconds != nil) { self.isVideoPaused = seconds != nil }
            self.fullScreenVideo = url
            self.recordPosition()
        }
    }

    private func seekFullScreen(to seconds: Double) {
        guard let video = fullScreenPlayer else { return }
        video.seek(to: seconds)
        videoClock.elapsed = min(max(seconds, 0), video.duration)
    }

    /// Stops and releases the full-screen video and drops every choice still checked or prepared, as the operator's stop does.
    private func stopFullScreen() {
        fullScreenChoices.dropAll()
        endFullScreen()
    }

    /// Releases the full-screen video, as its own end does, which keeps a video chosen meanwhile; the background resumes and the lyrics show unless cleared.
    private func endFullScreen() {
        guard let video = fullScreenPlayer else { return }
        video.stop()
        fullScreenPlayer = nil
        (videoClock.elapsed, videoClock.duration) = (0, 0)
        if isVideoPaused { isVideoPaused = false }
        fullScreenVideo = nil
        backgroundVideo?.start()
        recordPosition()
    }

    /// Lists the media of the library folder chosen last on `mediaQueue`; it runs again when a chosen folder opens, so the list follows the choice.
    private func loadMedia() {
        mediaLoads += 1
        let load = mediaLoads, chosen = chosenFolder
        mediaQueue.async {
            let listed = (try? Self.chosenLibrary(chosen)?.media()) ?? []
            DispatchQueue.main.async { [weak self] in self?.showMedia(listed, load: load) }
        }
    }

    /// Copies each file into the library, creating it the first time, then lists the media; the others still import when one fails.
    private func importMedia(_ files: [URL]) {
        guard !files.isEmpty else { return }
        mediaLoads += 1
        let load = mediaLoads, chosen = chosenFolder, fileJobs = fileQueue, diagnostics = diagnostics
        isImportingMedia = true
        mediaQueue.async {
            // The folder chosen last, once the choices asked for before opened, as for writes; no job on `fileQueue` waits for `mediaQueue`.
            let library = Result { try Library.open(fileJobs.sync { chosen.withLock { $0 } }) }
            // A library that cannot open is one failure, logged once, whatever the number of files.
            if case .failure(let error) = library { diagnostics.failed("Some files could not be added.", error, .media) }
            let refused = files.filter { file in
                guard case .success(let opened) = library else { return true }
                do { _ = try opened.importMedia(file); return false } catch { diagnostics.failed("Some files could not be added.", error, .media); return true }
            }.map(\.lastPathComponent)
            let listed = (try? library.get().media()) ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isImportingMedia = false
                self.showMedia(listed, load: load)
                self.retryCueImages()
                guard !refused.isEmpty else { return }
                self.alert = AppAlert(title: Strings.text("Some files could not be added."),
                                      message: String(format: Strings.text("These files are not images or videos, or could not be read:\n%@"), refused.joined(separator: "\n")))
            }
        }
    }

    /// Publishes a media list unless a newer list or import started after it.
    private func showMedia(_ files: [MediaFile], load: Int) {
        if load == mediaLoads, files != mediaFiles { mediaFiles = files }
    }

    // MARK: Song backgrounds (issue #127)

    /// Stores an image or video of the library as the song's or a part's background, through `importMedia`, which returns a file of `Media/` as it is.
    /// Empty containers are removed; the same value again, or a section the song does not have, changes nothing.
    private func setSongBackground(_ section: String?, _ file: URL?) {
        guard section.map({ id in song.sections.contains { $0.id == id } }) ?? true else { return }
        let id = song.id, key = "\(id)/\(section ?? "")", choice = (songBackgroundChoices[key] ?? 0) + 1
        songBackgroundChoices[key] = choice
        guard let file else { return storeSongBackground(section, nil) }
        write("Some files could not be added.", message: String(format: Strings.text("These files are not images or videos, or could not be read:\n%@"), file.lastPathComponent),
              { try Library.open($0).importMedia(file) }) { [weak self] media in
            guard let self else { return }
            self.retryCueImages()
            let isVideo = UTType(filenameExtension: (media.path as NSString).pathExtension)?.conforms(to: .movie) == true
            if self.song.id == id, self.songBackgroundChoices[key] == choice { self.storeSongBackground(section, ThemeBackground(kind: isVideo ? .video : .image, media: media)) }
        }
    }

    /// Stores a background of the prepared song, as `setSongBackground` describes; a section the song no longer has changes nothing.
    private func storeSongBackground(_ section: String?, _ value: ThemeBackground?) {
        guard section.map({ id in song.sections.contains { $0.id == id } }) ?? true else { return }
        guard conflicts[song.id] == nil else { return changeRefused() }
        var backgrounds = song.backgrounds ?? SongBackgrounds()
        if let section {
            var sections = backgrounds.sections ?? [:]
            sections[section] = value
            backgrounds.sections = sections.isEmpty ? nil : sections
        } else {
            backgrounds.defaultBackground = value
        }
        let isEmpty = backgrounds.defaultBackground == nil && backgrounds.sections == nil && backgrounds.unknown.isEmpty
        guard (isEmpty ? nil : backgrounds) != song.backgrounds else { return }
        var edited = song
        edited.backgrounds = isEmpty ? nil : backgrounds
        song = edited
        preparedSongChanged()
    }

    /// Opens and reconciles the index off the main thread, then shows it on the main thread; until then the list is empty.
    private func openLibraryIndex() {
        if watchesLibrary, watchedFolder != libraryFolder {
            let folder = libraryFolder
            watchedFolder = folder
            watcher = LibraryWatcher(folder: folder) { [weak self] change in DispatchQueue.main.async { self?.libraryChanged(change, in: folder) } }
            if watcher == nil { diagnostics.record(DiagnosticEvent(name: "libraryNotWatched"), .library) }
        }
        loadPresentations()
        loadPlans()
        loadConflicts()
        libraryLoads += 1
        let load = libraryLoads, folder = libraryFolder
        (index, invalidFiles) = (nil, [])
        showLibrary(problems: true)
        guard let indexURL, Library.exists(at: folder) else { return isLibraryLoading = false }
        isLibraryLoading = true
        indexQueue.async {
            let opened = Result { () throws -> (LibraryIndex, ReconcileReport) in
                let library = try Library.open(folder)
                let index = try LibraryIndex(library: library, at: indexURL(library))
                return (index, try index.reconcile())
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, load == self.libraryLoads else { return }
                self.isLibraryLoading = false
                self.library("The library folder could not be opened.") {
                    let (index, report) = try opened.get()
                    let reason = Strings.text("This file is not a valid song file.")
                    self.invalidFiles = report.problems.map { LibraryProblem(file: $0.url.lastPathComponent, reason: reason) }.sorted { $0.file < $1.file }
                    self.index = index
                }
                self.showLibrary(problems: true)
            }
        }
    }

    /// Handles what FSEvents reported in library `folder` (ADR 0013, section 3), as a step on `fileQueue`, in order with reads and saves; a report
    /// from a folder that is no longer the library is ignored. Only the files the app read or wrote, recorded in `saveCheck`, are changes to
    /// apply, and one holding the bytes recorded is the app's own write (ADR 0007, rule 4); any other item file changed, such as a copy a sync
    /// tool made, only lists the library again, where it shows (ADR 0007, rule 6). A rescan lists the library again and checks the files
    /// recorded, so its work follows what is open, not the size of the library. Journaled by counts only.
    func libraryChanged(_ change: LibraryChange, in folder: URL) {
        guard folder == libraryFolder else { return }
        let check = saveCheck, reported: [URL]? = if case .files(let files) = change { files } else { nil }
        readInOrder({ () -> (changes: [LibraryFileChange], listed: Bool, media: Bool) in
            var (changes, listed, media) = ([LibraryFileChange](), reported == nil, reported == nil)
            for file in Set(reported ?? check.recordedFiles).sorted(by: { $0.path < $1.path }) {
                guard let path = Self.path(of: file, in: folder) else { continue }
                if path.first == "Media" { media = true }
                guard let kind = Self.kind(of: path), let change = check.change(of: file) else { continue }
                listed = true
                guard let id = change.id else { continue }
                let version = change.read.flatMap { try? ConflictVersions.version(kind, $0.data) }
                changes.append((file, change.read, id, version?.header.id == id ? version : nil))
            }
            return (changes, listed, media)
        }) { [weak self] read in
            guard let self, let found = try? read.get() else { return }
            if found.media { self.loadMedia() }
            if found.listed || !found.changes.isEmpty { self.apply(found.changes, rescan: reported == nil) }
        }
    }

    /// A recorded item file changed outside the app: its bytes, nil when gone, its item, and that item as the file holds it now, if it does.
    private typealias LibraryFileChange = (file: URL, read: FileRead?, id: UUID, version: ConflictVersions.Version?)

    /// The path components of `file` inside `folder`, through any symbolic link of either, as FSEvents names files; nil outside it.
    private nonisolated static func path(of file: URL, in folder: URL) -> [String]? {
        let base = folder.resolvingSymlinksInPath().pathComponents
        let path = file.deletingLastPathComponent().resolvingSymlinksInPath().pathComponents + [file.lastPathComponent]
        return path.count > base.count && path.starts(with: base) ? Array(path.dropFirst(base.count)) : nil
    }

    /// The kind of an item file of the library, by its path in it; nil for any other file.
    private nonisolated static func kind(of path: [String]) -> ConflictKind? {
        guard path.count == 2, let name = path.last, !name.hasPrefix(".") else { return nil }
        switch path[0] {
        case "Songs" where name.hasSuffix(".song.json"): return .song
        case "Plans" where name.hasSuffix(".plan.json"): return .plan
        case "Presentations" where name.hasSuffix(".presentation.json"): return .presentation
        default: return nil
        }
    }

    /// Applies the recorded item files changed outside the app, then lists the library again. The open service or prepared song becomes a
    /// conflict when it has unsaved edits, saved to a copy like any save that finds its file changed; a song whose edits do not validate yet
    /// keeps the record its save will find changed, and the operator is told. Otherwise the prepared song is reloaded and the service and the
    /// songs and presentations of the program too (`reloadKept`), each recording its bytes; a presentation has no unsaved edits, since Scaling
    /// writes its file at once. Nothing on air changes: an item of the service on air keeps its version until the service is opened again, and
    /// that is told once per change (`tell`). An item gone, or holding another item now, keeps its content and its record, so its next save goes
    /// to a copy; an item in conflict waits for the conflict view.
    private func apply(_ changes: [LibraryFileChange], rescan: Bool) {
        diagnostics.record(DiagnosticEvent(name: rescan ? "libraryRescanned" : "libraryChanged", activity: "files=\(changes.count)"), .library)
        openLibraryIndex()
        for change in changes where conflicts[change.id] == nil {
            let id = change.id
            if id == program.plan.id, hasUnsavedServiceChanges, !discardsService { saveService(); continue }
            if id == song.id, song != storedSong {
                if (try? song.validate()) != nil { unsavedSong = nil; saveInOrder { [weak self, song] in self?.saveSong(song) } }
                else { tell(change, AppAlert(title: Strings.text(ConflictKind.song.title), message: "")) }
                continue
            }
            guard let version = change.version, let read = change.read else { continue }
            if id == song.id, case .song(let edited) = version { open(edited, from: change.file, read: read) }
            if isOnAir, id == program.plan.id || program.songs[id] != nil || program.presentations[id] != nil {
                tell(change, AppAlert(title: Strings.text("Open the service again once it is off air to see the version kept."), message: ""))
            } else if case .plan(let plan) = version {
                if id == program.plan.id { loadService { _ in (plan, change.file, read) } }
            } else {
                opened(change.file, read, id: id)
                reloadKept(version)
            }
        }
    }

    /// Shows `alert` for a change once per file and bytes, and never over another alert showing; a change not shown is told by a later report.
    private func tell(_ change: LibraryFileChange, _ alert: AppAlert) {
        guard self.alert == nil, let data = change.read?.data, toldChanges[change.file] != data else { return }
        toldChanges[change.file] = data
        self.alert = alert
    }

    /// The window closed `shown`: another alert may show.
    func alertClosed(_ shown: AppAlert) { if alert == shown { alert = nil } }

    /// Reads the library's presentation files on `fileQueue`, in the folder chosen last; a missing library or one that cannot be read lists none.
    private func loadPresentations() {
        presentationLoads += 1
        let load = presentationLoads, chosen = chosenFolder
        readFiles({ try Self.chosenLibrary(chosen)?.presentations().presentations ?? [] }) { [weak self] read in
            guard let self, load == self.presentationLoads else { return }
            let listed = (try? read.get()) ?? []
            if listed != self.libraryPresentations { self.libraryPresentations = listed }
        }
    }

    /// Reads the library's plans for `libraryPlans` like `loadPresentations`; a missing library lists none, and a read that fails keeps the last good list.
    /// An unchanged list is not published again, so the menus are not rebuilt.
    func loadPlans() {
        planLoads += 1
        let load = planLoads, chosen = chosenFolder
        readFiles({ try Self.chosenLibrary(chosen)?.plans() }) { [weak self] read in
            guard let self, load == self.planLoads, case .success(let listed) = read else { return }
            if listed?.plans != self.libraryPlans?.plans { self.libraryPlans = listed }
        }
    }

    /// Lists the conflict copies of the library for `conflicts` like `loadPlans`.
    private func loadConflicts() {
        conflictLoads += 1
        let load = conflictLoads, chosen = chosenFolder
        readFiles({ try Self.chosenLibrary(chosen)?.conflicts() ?? [] }) { [weak self] read in
            guard let self, load == self.conflictLoads, case .success(let listed) = read else { return }
            let conflicts = Dictionary(listed.map { ($0.id, $0) }) { first, _ in first }
            if conflicts != self.conflicts { self.conflicts = conflicts }
            // A version that could not be read is read again whenever the conflicts are listed.
            if let shown = self.conflictVersions, shown.failed, conflicts[shown.conflict.id] != nil { self.compareConflict(shown.conflict.id) }
        }
    }

    /// The library in the folder chosen last, off the main actor; nil when that folder is not a library, so listing never creates one.
    private nonisolated static func chosenLibrary(_ chosen: OSAllocatedUnfairLock<URL>) throws -> Library? {
        let folder = chosen.withLock { $0 }
        return Library.exists(at: folder) ? try Library.open(folder) : nil
    }

    /// Lists the songs that match the search and, when asked, the problems; a failing index is reported.
    private func showLibrary(problems: Bool = false) {
        library("The library folder could not be opened.") {
            guard let index else { (librarySongs, libraryProblems) = ([], invalidFiles); return }
            let searching = librarySearch.contains { $0.isLetter || $0.isNumber }
            librarySongs = try searching ? index.search(librarySearch, limit: 10_000) : index.allSongs()
            guard problems else { return }
            let reason = Strings.text("Another file has the same song ID.")
            libraryProblems = try invalidFiles + index.filesWithDuplicateIDs().map { LibraryProblem(file: $0.lastPathComponent, reason: reason) }
        }
    }

    /// Runs a library operation; a failure becomes an alert with the localized title.
    private func library(_ title: String, _ operation: () throws -> Void) {
        do { try operation() } catch { fail(english: title, Strings.libraryMessage(for: error), error) }
    }

    /// Shows a failure in `alert` with `title` localized, once its cause is logged and journaled by the English `title` (ADR 0014).
    private func fail(english title: String, _ message: String, _ error: any Error, _ category: Diagnostics.Category = .library) {
        diagnostics.failed(title, error, category)
        alert = AppAlert(title: Strings.text(title), message: message)
    }

    private var outputsShown: [Bool] { [isAudienceOutputShown, isKeyOutputShown, isStageOutputShown] }

    /// Hands what is on air to `recovery`, which writes it only when it changed, and runs `positionTimer` only while a full-screen video plays.
    private func recordPosition() {
        if fullScreenVideo == nil || isVideoPaused {
            positionTimer?.invalidate()
            positionTimer = nil
        } else if positionTimer == nil {
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] timer in
                guard let self else { return timer.invalidate() }
                MainActor.assumeIsolated { self.recordPosition() }
            }
            RunLoop.main.add(timer, forMode: .common)
            positionTimer = timer
        }
        guard !holdsRecord else { return }
        let live = liveItem
        recovery.record(LivePosition(plan: program.plan.id, serviceFile: serviceFile?.path, item: live.map { program.plan.items[$0].id },
                                     slide: live.map { programIndex - program.range(of: $0).lowerBound }, cleared: isCleared, background: .init(background),
                                     video: fullScreenVideo.map { .init(path: $0.path, paused: isVideoPaused, seconds: videoClock.elapsed) },
                                     outputs: zip([OutputRole.audience, .key, .stage], outputsShown).filter(\.1).map(\.0)))
    }

    /// Journals what an operator's command changed on air: a slide gone live by its item's kind and id, a clear, and an output shown, hidden,
    /// or lost with its display. Never a title or words.
    private func journal(_ command: AppCommand, since before: (index: Int, cleared: Bool, outputs: [Bool])) {
        switch command {
        case .nextSlide, .previousSlide, .goToSlide:
            guard let live = liveItem, !isCleared, programIndex != before.index || before.cleared else { break }
            let item = program.plan.items[live], slide = programIndex - program.range(of: live).lowerBound
            diagnostics.record(DiagnosticEvent(live: item, slide: slide), .output)
        case .clearSlide, .clearAll: diagnostics.record(DiagnosticEvent(name: command.diagnosticName), .output)
        default: break
        }
        let hidden: [AppCommand] = [.showAudienceOutput(false), .showKeyOutput(false), .showStageOutput(false)]
        for (role, (was, now)) in zip([OutputRole.audience, .key, .stage], zip(before.outputs, outputsShown)) where was != now {
            diagnostics.record(DiagnosticEvent(name: now ? "outputShown" : hidden.contains(command) ? "outputHidden" : "outputLost", output: role.rawValue), .output)
        }
    }

    /// Replaces the primary-language words of a section, keeping each line's other fields, and rebuilds the slides.
    private func setLines(_ sectionID: String, _ lines: [String]) {
        let texts = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !texts.isEmpty, let index = song.sections.firstIndex(where: { $0.id == sectionID }) else { return }
        let old = song.sections[index].lines
        guard texts != old.map({ $0.text[song.language] ?? "" }) else { return }
        var edited = song
        edited.sections[index].lines = texts.enumerated().map { offset, text in
            var line = old.indices.contains(offset) ? old[offset] : SongLine(text: [:])
            line.text[song.language] = text
            return line
        }
        song = edited
        parts = SongPart.parts(of: song, mode: repetitionMode)
        slides = parts.flatMap(\.slides)
        if liveIndex >= slides.count { liveIndex = slides.count - 1 }
        preparedSongChanged()
    }

    /// Changes the order of the default arrangement, creating one when the song has none; `edit` returns the part to select, or nil to ignore the command.
    /// Each entry keeps the index of the part it was, so the live slide stays on the same part; a section that leaves every order and has no words leaves the song.
    private func editOrder(adding section: SongSection? = nil, _ edit: (inout [(id: String, part: Int?)]) -> Int?) {
        var order: [(id: String, part: Int?)] = parts.enumerated().map { ($0.element.section.id, $0.offset) }
        guard let selected = edit(&order) else { return }
        var edited = song, arrangements = song.arrangements ?? []
        if let section { edited.sections.append(section) }
        if let index = arrangements.firstIndex(where: { $0.id == song.defaultArrangement }) {
            arrangements[index].sequence = order.map(\.id)
        } else {
            let id = (0...).lazy.map { $0 == 0 ? "default" : "default\($0 + 1)" }.first { id in !arrangements.contains { $0.id == id } }!
            arrangements.append(SongArrangement(id: id, name: "Default", sequence: order.map(\.id)))
            edited.defaultArrangement = id
        }
        edited.arrangements = arrangements
        let unused = Set(parts.map(\.section.id)).subtracting(arrangements.flatMap(\.sequence))
        edited.sections.removeAll { unused.contains($0.id) && !hasWords($0) }
        let newParts = SongPart.parts(of: edited, mode: repetitionMode), newSlides = newParts.flatMap(\.slides)
        guard !newSlides.isEmpty else { return }
        let live = order.firstIndex { $0.part == livePart }.map { newParts[$0].firstSlide + liveIndex - parts[livePart].firstSlide }
        (song, parts, slides) = (edited, newParts, newSlides)
        let index = min(live ?? liveIndex, slides.count - 1)
        if index != liveIndex { liveIndex = index }
        if selected != selectedPart { selectedPart = selected }
        preparedSongChanged()
    }

    /// Whether a section has words other than the placeholder a new section starts with.
    private func hasWords(_ section: SongSection) -> Bool {
        section.lines.contains { line in
            let text = (line.text[song.language] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && text != Strings.newSectionText(section)
        }
    }

    /// Adds a section of a kind with the next free number and id, one placeholder line, and inserts it in the order.
    private func addSection(_ kind: SongSectionKind, at index: Int) {
        let numbers = song.sections.filter { $0.kind == kind }.map { $0.number ?? 1 }
        let number = numbers.max().map { $0 + 1 } ?? (kind == .verse ? 1 : nil)
        let prefix = kind == .prechorus ? "p" : String(kind.rawValue.prefix(1))
        let id = ((number ?? 1)...).lazy.map { "\(prefix)\($0)" }.first { id in !song.sections.contains { $0.id == id } }!
        var section = SongSection(id: id, kind: kind, number: number, lines: [])
        section.lines = [SongLine(text: [song.language: Strings.newSectionText(section)])]
        editOrder(adding: section) { order in
            guard (0...order.count).contains(index) else { return nil }
            order.insert((id, nil), at: index)
            return index
        }
    }

    /// Rebuilds the parts for a repetition mode; the live slide keeps its place in its part, or in the run's first part when its part has no slides.
    private func setRepetitionMode(_ mode: RepetitionMode) {
        settings?.repetitionMode = mode
        guard mode != repetitionMode else { return }
        let newParts = SongPart.parts(of: song, mode: mode), live = max(livePart, 0), offset = liveIndex - parts[live].firstSlide
        let part = newParts[...live].lastIndex { !$0.slides.isEmpty } ?? 0
        let index = liveIndex < 0 ? -1 : newParts[part].firstSlide + min(offset, max(newParts[part].slides.count - 1, 0))
        (repetitionMode, parts, slides) = (mode, newParts, newParts.flatMap(\.slides))
        if index != liveIndex { liveIndex = index }
        rebuildProgram()
    }

    private func open(_ song: Song, from file: URL, read: FileRead?) {
        load(song)
        if self.song == song { (openSongFile, storedSong) = (file, song); if let read { opened(file, read, id: song.id) } }
    }

    private func load(_ song: Song) {
        let parts = SongPart.parts(of: song, mode: repetitionMode), slides = parts.flatMap(\.slides)
        guard !slides.isEmpty else { return }
        (self.song, self.parts, self.slides) = (song, parts, slides)
        // Another song or version is prepared: it is not a draft until autosave keeps it as one.
        if draftSong != nil { draftSong = nil }
        if selectedPart != 0 { selectedPart = 0 }
        syncLiveIndex()
    }

    private func goToSlide(_ index: Int) {
        guard program.slides.indices.contains(index) else { return }
        let previous = cuePosition
        if index != programIndex { programIndex = index }
        if previewItem != nil { previewItem = nil }
        if isCleared { isCleared = false }
        syncLiveIndex()
        applyBackgroundCue(from: previous)
    }
}

/// The English titles of the writes autosave makes, told when one fails, which key its runs of failures.
private enum AutosaveWrite {
    static let song = "The song could not be saved.", service = "The service could not be saved.", draft = "This song is not valid and could not be kept as a draft."
}

/// The order of the operator's background or full-screen choices whose file is checked off the main actor (S1c, S1d): the last choice wins.
/// A valid result applies only when every choice made after it failed its check; it waits while a newer one is still checked and is dropped
/// once a newer one applied, so an older result never shows over a newer choice and an invalid newer choice never cancels a valid older one.
@MainActor private final class Choices {
    private(set) var latest = 0
    private var applied = 0, failed: Set<Int> = [], waiting: (choice: Int, apply: (Bool) -> Void)?
    private var settled: [Int: (Bool) -> Void] = [:], cancelled: Set<Int> = []

    /// Numbers a new choice; `settled` runs once it applies or is dropped, with false, or fails, with true.
    func make(settled: ((Bool) -> Void)? = nil) -> Int { latest += 1; self.settled[latest] = settled; return latest }
    /// Whether a choice made after the last one applied is still checked or prepared.
    var isChecking: Bool { (applied + 1 ..< latest + 1).contains { !failed.contains($0) } }

    /// Calls `apply` once for a choice that is ready: with true now when every newer choice failed, later when the newer ones still
    /// checked fail, or with false once a newer one applied, so the caller releases what it prepared.
    func succeed(_ choice: Int, _ handler: @escaping (Bool) -> Void) {
        let apply = { [weak self] (applies: Bool) in handler(applies); self?.settled.removeValue(forKey: choice)?(false) }
        guard choice > applied, choice > waiting?.choice ?? 0, !cancelled.contains(choice) else { return apply(false) }
        let older = waiting, applies = (choice + 1 ..< latest + 1).allSatisfy(failed.contains)
        if applies { (applied, failed, waiting) = (latest, [], nil) } else { waiting = (choice, apply) }
        older?.apply(false)
        if applies { apply(true) }
    }

    /// Records a choice that failed its check or its preparation, which may let the waiting older one apply.
    func fail(_ choice: Int) {
        defer { settled.removeValue(forKey: choice)?(true) }
        guard choice > applied else { return }
        failed.insert(choice)
        if let held = waiting { waiting = nil; succeed(held.choice, held.apply) }
    }

    /// Cancels a choice that has not applied: it never applies, like one that failed, and what it prepared is released.
    func cancel(_ choice: Int) {
        cancelled.insert(choice)
        if waiting?.choice == choice, let held = waiting { waiting = nil; held.apply(false) }
        fail(choice)
    }

    /// Drops every choice made so far, as the operator's stop does.
    func dropAll() { let held = waiting; (applied, failed, waiting) = (latest, [], nil); held?.apply(false) }
}
