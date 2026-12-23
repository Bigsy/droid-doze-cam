import XCTest
@testable import droiddozecam

final class CameraSetupTests: XCTestCase {
    private let identifier = "dev.fixture.camera"

    func testPendingApprovalIgnoresOldVersionsAndOtherExtensions() {
        let listing = """
        TEAM dev.fixture.camera (1/100) [terminated waiting to uninstall on reboot]
        * * TEAM dev.other.camera (1/200) [activated enabled]
        * TEAM dev.fixture.camera (1/201) [activated waiting for user]
        """
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: listing, identifier: identifier, running: false), .approvalRequired)
        XCTAssertEqual(CameraExtensionState.inspect(visible: true, listing: listing, identifier: identifier, running: true), .available)
    }

    func testOldUninstalledVersionsDoNotAskForRestartOrApproval() {
        let listing = """
        TEAM dev.fixture.camera (1/100) [terminated waiting to uninstall on reboot]
        TEAM dev.fixture.camera.other (1/200) [activated waiting for user]
        """
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: listing, identifier: identifier, running: false), .unavailable)
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: "", identifier: identifier, running: false), .unavailable)
    }

    func testPendingActivationRestartIsDistinctFromApproval() {
        let listing = "TEAM dev.fixture.camera (1/200) [activated waiting for reboot]"
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: listing, identifier: identifier, running: false), .restartRequired)
    }

    func testEnabledExtensionThatMacOSNeverStartedNeedsARestart() {
        let listing = """
        TEAM dev.fixture.camera (1/100) [terminated waiting to uninstall on reboot]
        * * TEAM dev.fixture.camera (1/200) [activated enabled]
        """
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: listing, identifier: identifier, running: false), .restartRequired)
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: listing, identifier: identifier, running: true), .unavailable)
    }

    func testWaitingForTheOldExtensionNeedsItToStayGone() async {
        // Gone, relaunched by macOS, then gone for good.
        var readings: [String?] = ["100", nil, nil, "100", nil]
        let running = await ExtensionManager.waitForExit(timeout: 2, settle: 0.1) { readings.count > 1 ? readings.removeFirst() : readings[0] }
        XCTAssertNil(running)
        XCTAssertEqual(readings.count, 1, "Must read past the relaunch")
        let stuck = await ExtensionManager.waitForExit(timeout: 0.1, settle: 0.05) { "100" }
        XCTAssertEqual(stuck, "100")
    }
}
