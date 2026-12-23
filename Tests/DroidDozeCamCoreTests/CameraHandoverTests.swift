#if os(macOS)
import XCTest
@testable import DroidDozeCamCore

final class CameraHandoverTests: XCTestCase {
    func testOnlyOlderNumericBuildsStepAside() {
        XCTAssertTrue(CameraHandover.shouldStepAside(build: "20261114102252", for: 20261222184035))
        XCTAssertFalse(CameraHandover.shouldStepAside(build: "20261222184035", for: 20261222184035))
        XCTAssertFalse(CameraHandover.shouldStepAside(build: "20261224000000", for: 20261222184035))
        for build in [nil, "", "1.2.3", "unknown"] { XCTAssertFalse(CameraHandover.shouldStepAside(build: build, for: .max)) }
        // No request leaves the state at zero.
        XCTAssertFalse(CameraHandover.shouldStepAside(build: "0", for: 0))
    }

    /// Goes through macOS notifications, as the app and the extension do. Build 2 is older than any real one,
    /// so an installed extension ignores it.
    func testRequestReachesARunningOlderExtensionAndEndsWithTheRequest() {
        let queue = DispatchQueue(label: "handover-test")
        let older = expectation(description: "older build asked to step aside")
        let newer = expectation(description: "same build left alone")
        newer.isInverted = true
        let observers = [CameraHandoverObserver(build: "1", queue: queue) { older.fulfill() },
                         CameraHandoverObserver(build: "2", queue: queue) { newer.fulfill() }]
        XCTAssertFalse(CameraHandover.isRequested(ofBuild: "1"))
        var request = CameraHandoverRequest(replacement: "2")
        XCTAssertNotNil(request)
        wait(for: [older, newer], timeout: 1)
        XCTAssertTrue(CameraHandover.isRequested(ofBuild: "1"), "A relaunched older extension must exit again")
        XCTAssertFalse(CameraHandover.isRequested(ofBuild: "2"))
        request = nil
        XCTAssertFalse(CameraHandover.isRequested(ofBuild: "1"))
        XCTAssertNil(CameraHandoverRequest(replacement: "1.2.3"))
        withExtendedLifetime(observers) {}
    }
}
#endif
