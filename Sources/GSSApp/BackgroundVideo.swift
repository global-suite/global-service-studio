import AVFoundation
import os
import SwiftUI

/// The player of a video background (ADR 0008): one muted, gapless loop that every audience output shares.
/// It is made once `isPlayableVideo` accepts the file, plays once it is live, and is stopped when another background replaces it.
@MainActor final class BackgroundVideo {
    let url: URL
    let player = AVQueuePlayer()
    private(set) var looper: AVPlayerLooper?
    private var observation: NSKeyValueObservation?

    /// A muted loop of a file `isPlayableVideo` accepted; AVFoundation opens the file as the player prepares it.
    init(url: URL) {
        self.url = url
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: AVURLAsset(url: url)))
    }

    /// Whether a local file is one AVFoundation can play and has a video track, checked off the main actor (ADR 0012, rules 3 and 5):
    /// only the answer comes back, never the asset. A missing file, a folder, a text file, or a check longer than `timeout` is not.
    nonisolated static func isPlayableVideo(at url: URL, timeout: TimeInterval = 5) async -> Bool {
        await withCheckedContinuation { continuation in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: continuation)
            let answer = { @Sendable (playable: Bool) in waiting.withLock { let first = $0; $0 = nil; return first }?.resume(returning: playable) }
            Task.detached { answer(await hasVideoTrack(url)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { answer(false) }
        }
    }

    private nonisolated static func hasVideoTrack(_ url: URL) async -> Bool {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) else { return false }
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isPlayable)) == true, let tracks = try? await asset.loadTracks(withMediaType: .video) else { return false }
        return !tracks.isEmpty
    }

    /// Calls `completion` once on the main thread when the first item is ready to play (true) or has failed (false).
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

    /// Starts the loop when the background goes live.
    func start() { player.play() }

    /// Stops the loop and lets go of its items, so the decoder is released with the player.
    func stop() {
        observation = nil
        player.pause()
        looper?.disableLooping()
        player.removeAllItems()
        looper = nil
    }
}

/// Draws a shared player into an output, filling it (aspect fill) or, for a full-screen video, whole (aspect fit).
/// The video is decoded once, however many outputs show it.
struct VideoLayerView: NSViewRepresentable {
    let player: AVPlayer
    var gravity: AVLayerVideoGravity = .resizeAspectFill

    func makeNSView(context: Context) -> PlayerView { PlayerView(player: player, gravity: gravity) }
    func updateNSView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        if view.playerLayer.videoGravity != gravity { view.playerLayer.videoGravity = gravity }
    }

    /// A view backed by an AVPlayerLayer.
    final class PlayerView: NSView {
        let playerLayer = AVPlayerLayer()

        init(player: AVPlayer, gravity: AVLayerVideoGravity = .resizeAspectFill) {
            super.init(frame: .zero)
            (playerLayer.player, playerLayer.videoGravity) = (player, gravity)
            layer = playerLayer
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }
    }
}
