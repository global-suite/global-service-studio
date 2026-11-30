import XCTest
@testable import GSSApp

/// Holds an object for a background thread to release; only one thread touches it at a time.
private final class Box: @unchecked Sendable { var object: AnyObject? }

/// The output controller is main-actor state, but its deinit must not trap when the last reference goes away off the main thread (ADR 0012).
final class OutputControllerReleaseTests: XCTestCase {
    func testTheOutputControllerCanBeReleasedOffTheMainThread() {
        let box = Box()
        MainActor.assumeIsolated { box.object = AudienceOutputController(state: AppState(), operatorWindow: nil, screens: { [] }) }
        let released = DispatchSemaphore(value: 0)
        Thread { box.object = nil; released.signal() }.start()
        XCTAssertEqual(released.wait(timeout: .now() + 5), .success)
        XCTAssertNil(box.object)
    }
}
