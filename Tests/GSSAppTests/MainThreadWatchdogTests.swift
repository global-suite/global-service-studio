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
        // Only stalls of the block count: a busy machine can stall the main thread during the warm-up too. Its duration is measured from
        // the ping, which the watchdog's timer can send late on a busy machine, so it lies between the threshold and the block's length
        // plus that delay; only the threshold is a stable bound.
        let block = watchdog.stalls.filter { $0.activity == "block" }
        XCTAssertEqual(block.count, 1, "\(watchdog.stalls)")
        XCTAssertGreaterThanOrEqual(block.first?.durationMs ?? 0, 100)
        XCTAssertGreaterThanOrEqual(block.first?.startSeconds ?? -1, 0)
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
        watchdog.setActivity("block")
        Thread.sleep(forTimeInterval: 0.3)
        // Only stalls of the block count: a busy machine can stall the main thread during the warm-up too.
        let block = { received.withLock { $0.filter { $0.activity == "block" } } }, deadline = Date().addingTimeInterval(5)
        while block().isEmpty, Date() < deadline { spin(0.05) }
        XCTAssertEqual(block().count, 1)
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
        // Only reports of the block count: a busy machine can stall the main thread during the warm-up too.
        let blockHangs = { hangs.withLock { $0.filter { $0.hang.activity == "block" } } }, blockStalls = { watchdog.stalls.filter { $0.activity == "block" } }
        let deadline = Date().addingTimeInterval(5)
        while blockHangs().isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        Thread.sleep(forTimeInterval: 0.7)
        let reported = blockHangs()
        XCTAssertEqual(reported.count, 1)
        XCTAssertEqual(hangs.withLock { $0.map(\.onMain) }.filter { $0 }, [], "never on the main thread")
        XCTAssertEqual(blockStalls(), [], "not answered yet")
        while blockStalls().isEmpty, Date() < deadline + 5 { spin(0.05) }
        XCTAssertEqual(blockStalls().count, 1)
        XCTAssertGreaterThanOrEqual(blockStalls().first?.durationMs ?? 0, (reported.first?.hang.durationMs ?? 0) + 600)
        XCTAssertEqual(blockHangs().count, 1)
    }

    func testAnIdleMainThreadReportsNoHang() {
        let hangs = OSAllocatedUnfairLock(initialState: 0)
        let watchdog = MainThreadWatchdog(interval: 0.05, threshold: 0.1, hangThreshold: 0.3, onHang: { _ in hangs.withLock { $0 += 1 } })
        watchdog.start()
        defer { watchdog.stop() }
        spin(0.8)
        XCTAssertEqual(hangs.withLock { $0 }, 0)
    }

    /// A hang threshold below the stall threshold, even negative, becomes the stall threshold instead of trapping.
    func testANegativeHangThresholdDoesNotTrap() {
        _ = MainThreadWatchdog(interval: 0.05, threshold: 0.1, hangThreshold: -1)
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
