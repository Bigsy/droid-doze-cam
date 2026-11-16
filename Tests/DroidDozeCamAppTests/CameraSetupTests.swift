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
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: listing, identifier: identifier), .approvalRequired)
        XCTAssertEqual(CameraExtensionState.inspect(visible: true, listing: listing, identifier: identifier), .available)
    }

    func testOldUninstalledVersionsDoNotAskForRestartOrApproval() {
        let listing = """
        TEAM dev.fixture.camera (1/100) [terminated waiting to uninstall on reboot]
        TEAM dev.fixture.camera.other (1/200) [activated waiting for user]
        """
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: listing, identifier: identifier), .unavailable)
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: "", identifier: identifier), .unavailable)
    }

    func testPendingActivationRestartIsDistinctFromApproval() {
        let listing = "TEAM dev.fixture.camera (1/200) [activated waiting for reboot]"
        XCTAssertEqual(CameraExtensionState.inspect(visible: false, listing: listing, identifier: identifier), .restartRequired)
    }
}
