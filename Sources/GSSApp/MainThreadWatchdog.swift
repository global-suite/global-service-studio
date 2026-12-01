import Foundation
import os

/// A time the main thread answered the watchdog later than its threshold.
public struct MainThreadStall: Codable, Equatable, Sendable {
    /// Seconds from `start()` to the ping the main thread answered late.
    public let startSeconds: Double
    /// How long the main thread took to answer, in milliseconds.
    public let durationMs: Double
    /// The activity label that was current when the stall began.
    public let activity: String
}

/// Watches the main thread from a background timer and records every stall above a threshold (issue #157, ADR 0012).
/// The outputs share the main thread, so a main-thread stall freezes the screens. The main thread only answers the ping:
/// it takes a lock and reads the clock, and never logs or records anything itself. Times use the uptime clock, so a Mac asleep is no stall.
public final class MainThreadWatchdog: Sendable {
    private struct State {
        /// Not Sendable; it is only touched under the lock.
        var timer: DispatchSourceTimer?
        var origin: UInt64 = 0
        var activity = ""
        /// The last activity changes with their times, and the label current before the oldest of them, so a stall is labelled by
        /// when it began even if the timer could not run during it.
        var changes: [(at: UInt64, label: String)] = []
        var earlier = ""
        /// The ping waiting for the main thread: its number and when it was sent.
        var ping: UInt64 = 0
        var sent: UInt64?
        /// When the main thread answered the ping, and whether it was reported as a hang before.
        var answer: UInt64?
        var hung = false
        var stalls: [MainThreadStall] = []

        func label(at time: UInt64) -> String { changes.last { $0.at <= time }?.label ?? earlier }

        /// The ping sent at `sent` waited until `end`, labelled by the activity current when it became late.
        func stall(sent: UInt64, end: UInt64, threshold: UInt64) -> MainThreadStall {
            MainThreadStall(startSeconds: Double(sent - origin) / 1e9, durationMs: Double(end - sent) / 1e6, activity: label(at: sent + threshold))
        }
    }

    private let interval: UInt64, threshold: UInt64, hangThreshold: UInt64
    private let queue = DispatchQueue(label: "GSS main thread watchdog", qos: .utility)
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let onStall, onHang: (@Sendable (MainThreadStall) -> Void)?

    /// Pings the main thread every `interval` seconds and records answers slower than `threshold` seconds in `stalls`; given `onStall`, it
    /// passes each to it instead and keeps none, so a watchdog that runs all session does not grow. `onStall` runs outside the lock, on the
    /// watchdog's queue or on the thread that calls `stop()`. A ping still unanswered after `hangThreshold` seconds, never less than `threshold`,
    /// goes to `onHang` once, on the watchdog's queue, with the time waited so far, so a main thread that never recovers still leaves a record.
    public init(interval: TimeInterval = 0.05, threshold: TimeInterval = 0.1, hangThreshold: TimeInterval = 2,
                onStall: (@Sendable (MainThreadStall) -> Void)? = nil, onHang: (@Sendable (MainThreadStall) -> Void)? = nil) {
        (self.interval, self.threshold, self.hangThreshold) = (UInt64(interval * 1e9), UInt64(threshold * 1e9), UInt64(max(hangThreshold, threshold) * 1e9))
        (self.onStall, self.onHang) = (onStall, onHang)
    }

    deinit { state.withLockUnchecked { $0.timer }?.cancel() }

    /// Starts a new recording, dropping the stalls of the previous one; does nothing while running.
    public func start() {
        // Created only when not running: libdispatch traps when a timer that was never resumed is released.
        let timer = state.withLockUnchecked { state -> DispatchSourceTimer? in
            guard state.timer == nil else { return nil }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .nanoseconds(Int(interval)), repeating: .nanoseconds(Int(interval)), leeway: .milliseconds(5))
            timer.setEventHandler { [weak self] in self?.tick() }
            state = State(timer: timer, origin: Self.now(), activity: state.activity, earlier: state.activity, ping: state.ping)
            return timer
        }
        timer?.resume()
    }

    /// Stops recording; the stalls stay readable. Called on the main thread, it counts as the answer to a ping still waiting.
    public func stop() {
        let now = Self.now(), onMain = Thread.isMainThread
        var stall: MainThreadStall?
        let timer = state.withLockUnchecked { state -> DispatchSourceTimer? in
            if onMain, state.sent != nil, state.answer == nil { state.answer = now }
            stall = settle(&state)
            defer { (state.timer, state.sent) = (nil, nil) }
            return state.timer
        }
        timer?.cancel()
        if let stall { onStall?(stall) }
    }

    /// Names what the app is doing, such as an operator action; stalls that begin while it is current carry it.
    public func setActivity(_ label: String) {
        let now = Self.now()
        state.withLockUnchecked { state in
            state.activity = label
            state.changes.append((now, label))
            if state.changes.count > 16 { state.earlier = state.changes.removeFirst().label }
        }
    }

    /// The stalls recorded since `start()`, oldest first; none when they go to `onStall`.
    public var stalls: [MainThreadStall] { state.withLockUnchecked { $0.stalls } }

    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// On the watchdog queue: records a late answer, else waits for the ping, reporting it once as a hang, else sends a new one.
    private func tick() {
        let now = Self.now()
        var stall: MainThreadStall?, hang: MainThreadStall?
        let ping = state.withLockUnchecked { state -> UInt64? in
            guard state.timer != nil else { return nil }
            if let sent = state.sent, state.answer == nil {
                if !state.hung, now > sent, now - sent > hangThreshold { (hang, state.hung) = (state.stall(sent: sent, end: now, threshold: threshold), true) }
                return nil
            }
            stall = settle(&state)
            state.ping += 1
            (state.sent, state.answer, state.hung) = (now, nil, false)
            return state.ping
        }
        if let hang { onHang?(hang) }
        if let stall { onStall?(stall) }
        if let ping { DispatchQueue.main.async { [weak self] in self?.answer(ping) } }
    }

    /// On the main thread: notes when the ping was answered; nothing else.
    private func answer(_ ping: UInt64) {
        let now = Self.now()
        state.withLockUnchecked { state in
            if state.timer != nil, state.ping == ping, state.sent != nil, state.answer == nil { state.answer = now }
        }
    }

    /// Returns the answered ping as a stall when it came later than the threshold, keeping it unless it goes to `onStall`.
    private func settle(_ state: inout State) -> MainThreadStall? {
        guard let sent = state.sent, let answer = state.answer, answer > sent, answer - sent > threshold else { return nil }
        let stall = state.stall(sent: sent, end: answer, threshold: threshold)
        if onStall == nil { state.stalls.append(stall) }
        return stall
    }
}
