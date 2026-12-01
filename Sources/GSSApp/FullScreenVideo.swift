import AVFoundation
import Combine

/// The position of the full-screen video, published about four times a second for the transport only,
/// so the outputs, which observe the app state, are not redrawn by the clock.
@MainActor final class VideoClock: ObservableObject {
    @Published var elapsed: Double = 0
    @Published var duration: Double = 0
}

/// The player of a full-screen video (ADR 0008): played once with sound on the chosen audio device, over every audience output.
/// It is made once `BackgroundVideo.isPlayableVideo` accepts the file, and released on stop.
@MainActor final class FullScreenVideo {
    let url: URL
    let player: AVPlayer
    /// Called on the main thread with the elapsed seconds, about four times a second while it plays.
    var onTime: ((Double) -> Void)?
    /// Called on the main thread when the video plays to its end.
    var onEnd: (() -> Void)?
    private var observation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    /// A player of a file `BackgroundVideo.isPlayableVideo` accepted; AVFoundation opens the file as the player prepares it.
    /// `audioOutputDeviceUID` is a Core Audio device UID; nil plays on the system default.
    init(url: URL, audioOutputDeviceUID: String?) {
        self.url = url
        player = AVPlayer(playerItem: AVPlayerItem(url: url))
        player.actionAtItemEnd = .pause
        player.audioOutputDeviceUniqueID = audioOutputDeviceUID
    }

    /// The length in seconds, once the item is ready; 0 before.
    var duration: Double {
        let seconds = player.currentItem?.duration.seconds ?? 0
        return seconds.isFinite ? seconds : 0
    }

    var elapsed: Double { player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0 }

    /// Calls `completion` once on the main thread when the item is ready to play (true) or has failed (false).
    func prepare(_ completion: @escaping @MainActor (Bool) -> Void) {
        observation = player.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self] player, _ in
            guard let status = player.currentItem?.status, status != .unknown else { return }
            DispatchQueue.main.async {
                guard let self, self.observation != nil else { return }
                self.observation = nil
                completion(status == .readyToPlay)
            }
        }
    }

    /// Starts the clock and the end notification when the video goes live, and plays it unless `playing` is false (a resumed video stays paused).
    func start(playing: Bool = true) {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { if time.seconds.isFinite { self?.onTime?(time.seconds) } }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onEnd?() }
        }
        if playing { player.play() }
    }

    /// Moves to a position, clamped to the video.
    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: min(max(seconds, 0), duration), preferredTimescale: 600))
    }

    /// Stops playing and lets go of the item, so the decoder is released with the player.
    func stop() {
        observation = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        (timeObserver, endObserver, onTime, onEnd) = (nil, nil, nil, nil)
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}
