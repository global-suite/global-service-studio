import os
import XCTest
@testable import GSSApp

/// The main-thread watchdog of the live measurement (issue #157). Tolerances are wide so a busy CI machine does not fail them.
final class MainThreadWatchdogTests: XCTestCase {
    /// Lets the main queue answer the watchdog's pings for a while.
    private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func testBlockedMainThreadRecordsOneStallWithTheActivitySetBeforeIt() {
        let watchdog = MainThreadWatchdog(interval: 0.05, threshold: 0.1)
        watchdog.start()
        defer { watchdog.stop() }
        spin(0.2)
        watchdog.setActivity("block")
        Thread.sleep(forTimeInterval: 0.3)
        watchdog.setActivity("idle")
        spin(0.3)
        XCTAssertEqual(watchdog.stalls.count, 1, "\(watchdog.stalls)")
        XCTAssertEqual(watchdog.stalls.first?.activity, "block")
        XCTAssertEqual(watchdog.stalls.first?.durationMs ?? 0, 300, accuracy: 150)
        XCTAssertGreaterThanOrEqual(watchdog.stalls.first?.startSeconds ?? -1, 0)
    }

    /// A busy machine can delay the watchdog's timer for the whole stall; the stall still carries the label set before it, not the next one.
    func testAStallKeepsItsActivityWhenTheTimerDoesNotFireDuringIt() {
        // The first ping is sent 1 s after start, during the block; the next tick is 2 s after start, after it, so no tick happens between
        // the ping and its late answer. Before the block the main thread is free, so no earlier stall can start then.
        let watchdog = MainThreadWatchdog(interval: 1, threshold: 0.1)
        watchdog.start()
        watchdog.setActivity("before")
        spin(0.9)
        watchdog.setActivity("block")
        Thread.sleep(forTimeInterval: 0.9)
        watchdog.setActivity("idle")
        spin(0.3)
        watchdog.stop()
        XCTAssertEqual(watchdog.stalls.map(\.activity), ["block"])
    }

    /// A watchdog that runs all session hands each stall to `onStall` and keeps none, so its list cannot grow (ADR 0014).
    func testStallsGivenToOnStallAreNotKept() {
        let received = OSAllocatedUnfairLock(initialState: [MainThreadStall]())
        let watchdog = MainThreadWatchdog(interval: 0.05, threshold: 0.1, onStall: { stall in received.withLock { $0.append(stall) } })
        watchdog.start()
        defer { watchdog.stop() }
        spin(0.2)
        Thread.sleep(forTimeInterval: 0.3)
        let deadline = Date().addingTimeInterval(5)
        while received.withLock({ $0.isEmpty }), Date() < deadline { spin(0.05) }
        XCTAssertEqual(received.withLock { $0.count }, 1)
        XCTAssertEqual(watchdog.stalls, [])
    }

    /// A ping still unanswered past the hang threshold is reported once, off the main thread, before the main thread answers.
    func testAHangIsReportedOncePerPingOffTheMainThreadBeforeTheAnswer() {
        let hangs = OSAllocatedUnfairLock(initialState: [(hang: MainThreadStall, onMain: Bool)]())
        let watchdog = MainThreadWatchdog(interval: 0.05, threshold: 0.1, hangThreshold: 0.3, onHang: { hang in hangs.withLock { $0.append((hang, Thread.isMainThread)) } })
        watchdog.start()
        defer { watchdog.stop() }
        spin(0.2)
        watchdog.setActivity("block")
        let deadline = Date().addingTimeInterval(5)
        while hangs.withLock({ $0.isEmpty }), Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        Thread.sleep(forTimeInterval: 0.7)
        let reported = hangs.withLock { $0 }
        XCTAssertEqual(reported.map(\.hang.activity), ["block"])
        XCTAssertEqual(reported.map(\.onMain), [false])
        XCTAssertEqual(watchdog.stalls, [], "not answered yet")
        while watchdog.stalls.isEmpty, Date() < deadline + 5 { spin(0.05) }
        XCTAssertEqual(watchdog.stalls.map(\.activity), ["block"])
        XCTAssertGreaterThanOrEqual(watchdog.stalls.first?.durationMs ?? 0, (reported.first?.hang.durationMs ?? 0) + 600)
        XCTAssertEqual(hangs.withLock { $0.count }, 1)
    }

    func testIdleMainThreadRecordsNoStall() {
        let watchdog = MainThreadWatchdog(interval: 0.05, threshold: 0.1)
        watchdog.start()
        defer { watchdog.stop() }
        spin(0.5)
        XCTAssertEqual(watchdog.stalls, [])
    }

    func testStopEndsRecording() {
        let watchdog = MainThreadWatchdog(interval: 0.05, threshold: 0.1)
        watchdog.start()
        spin(0.2)
        watchdog.stop()
        Thread.sleep(forTimeInterval: 0.3)
        spin(0.3)
        XCTAssertEqual(watchdog.stalls, [])
    }
}
