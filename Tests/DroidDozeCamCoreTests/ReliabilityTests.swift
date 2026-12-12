import XCTest
@testable import DroidDozeCamCore

final class ReliabilityTests: XCTestCase {
    func testCallKeepsPhoneAcrossRateChangePauseFailureAndDisconnect() throws {
        let first = ADBDevice.parse("A device usb:1")
        let other = ADBDevice.parse("B device usb:2")
        let known = ["B", "A"]
        var policy = OnDemandPolicy()
        let settings = CameraCaptureSettings.standard
        XCTAssertTrue(policy.wantsCapture(demand: true, paused: false))
        let selected = try policy.selectPhone(first, known: known)
        policy.started(settings, fps: 30, serial: selected.serial)
        XCTAssertEqual(policy.update(now: 1, wanted: true, desired: settings, requestedFPS: 60, sessionFinished: false).count, 1)
        XCTAssertEqual(policy.update(now: 2, wanted: true, desired: settings, requestedFPS: 60, sessionFinished: true), [.start])
        XCTAssertEqual(try policy.selectPhone(first + other, known: known).serial, "A")
        policy.started(settings, serial: "A")
        _ = policy.update(now: 3, wanted: true, desired: settings, sessionFinished: true)
        XCTAssertFalse(policy.wantsCapture(demand: nil, paused: false))
        XCTAssertFalse(policy.wantsCapture(demand: true, paused: true))
        XCTAssertTrue(policy.wantsCapture(demand: true, paused: false))
        XCTAssertThrowsError(try policy.selectPhone(other, known: known))
        XCTAssertThrowsError(try policy.selectPhone(first + other, known: ["B"]))
        XCTAssertFalse(policy.wantsCapture(demand: false, paused: true))
        XCTAssertEqual(try policy.selectPhone(first + other, known: known).serial, "B")
    }

    func testPauseSurvivesServiceRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let menu = CameraPause(directory: directory)
        XCTAssertFalse(menu.isPaused)
        try menu.set(true)
        XCTAssertTrue(CameraPause(directory: directory).isPaused)
        try menu.set(false)
        XCTAssertFalse(CameraPause(directory: directory).isPaused)
    }

    func testSustainedFasterInputRespectsOutputRate() {
        for (input, output) in [(60.0, 30.0), (30, 25), (30, 15), (120, 60), (60, 29.97)] {
            var pacer = FramePacer()
            let period = 1 / output
            var due: Double?
            var count = 0
            func emit(_ now: Double) {
                count += 1
                pacer.emitted(now: now, period: period)
                due = nil
            }
            for index in 0..<Int(60 * input) {
                let now = 100 + Double(index) / input
                if let deadline = due, deadline <= now, pacer.delayEnded() { emit(deadline) }
                switch pacer.frameArrived(now: now, period: period) {
                case .emit: emit(now)
                case .emitAfter(let delay): due = now + delay
                case nil: break
                }
            }
            XCTAssertEqual(Double(count), 60 * output, accuracy: 1, "\(input) → \(output)")
        }
    }

    func testFrameRatesUseMeasuredCountersAndHandleOlderExtensions() {
        func sample(_ count: UInt64?) -> StreamDiagnostics {
            StreamDiagnostics(seconds: 2, received: 118, sent: count, previousSent: 300,
                              dropped: 5, decoder: "Hardware", source: "1920×1080", fallback: true)
        }
        XCTAssertEqual(sample(360).inputFPS, 59)
        XCTAssertEqual(sample(360).outputFPS, 30)
        XCTAssertNil(sample(nil).outputFPS)
        XCTAssertNil(sample(10).outputFPS)
    }

    func testFallbackStaysOnSameCameraAndPreservesChoices() throws {
        var c = try Configuration.parse(["serve"])
        c.serial = "A"
        c.cameraID = "2"
        c.cameraZoom = 2.5
        c.fps = 120
        c.androidSize = .fullHD
        let attempts = c.cameraAttempts
        XCTAssertEqual(attempts.map(\.fps), [120, 60, 30, 30, 30, 30])
        XCTAssertEqual(attempts.suffix(3).map(\.size), [.fullHD, .hd, .vga])
        XCTAssertTrue(attempts.allSatisfy { $0.serial == "A" && $0.cameraID == "2" && $0.cameraZoom == 2.5 })
        XCTAssertTrue(attempts.suffix(3).allSatisfy { $0.androidSize == nil })
        XCTAssertTrue(attempts.allSatisfy { $0.captureSettings.isSupported })
        XCTAssertEqual(c, attempts.first)
        c.fpsIsExplicit = true
        XCTAssertEqual(c.cameraAttempts, [c])
        c.fpsIsExplicit = false
        c.androidSizeIsExplicit = true
        XCTAssertEqual(c.cameraAttempts, [c])
    }

    func testCamera2CapabilitiesAndMissingFields() throws {
        let listing = """
          --camera-id=0 (back, 3840x2160, fps={30, 60}, ev=-3:3:0.5, focus=12.5, wb=2568)
          --camera-id=1 (front, 1920x1080, focus=0.0, wb=)
          --camera-id=2 (back, 1920x1080)
        """
        let cameras = AndroidCameraInfo.parse(listing)
        XCTAssertEqual(cameras.count, 3)
        let main = try XCTUnwrap(cameras.first)
        XCTAssertEqual(main.exposureSteps, Array(-3...3))
        XCTAssertEqual(main.exposureStepEV, 0.5)
        XCTAssertEqual(main.maximumFocus, 12.5)
        XCTAssertEqual(main.whiteBalanceModes, [2, 5, 6, 8])
        for fixed in cameras.dropFirst() {
            XCTAssertNil(fixed.maximumFocus)
            XCTAssertTrue(fixed.whiteBalanceModes.isEmpty)
            XCTAssertTrue(fixed.exposureSteps.isEmpty)
        }
    }

    func testLensSettingsAreScopedValidatedAndRetainedOnRateAndZoomChanges() throws {
        let suite = "DroidDozeCamTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CameraSettingsStore(defaults: defaults)
        let tuning = CameraTuning(exposureSteps: -2, focus: 0, whiteBalance: 5)
        let settings = CameraCaptureSettings(size: .fullHD, fps: 60, bitrate: 20_000_000, facing: "back", tuning: tuning)
        store.writeCapture(settings, for: "A")
        XCTAssertEqual(store.readCapture(for: "A").tuning, tuning)
        XCTAssertEqual(store.readCapture(for: "B").tuning, CameraTuning())
        XCTAssertEqual(settings.matching(requestedFPS: 30).withCameraControls(zoom: 3).tuning, tuning)
        XCTAssertFalse(settings.sameExceptCameraControls(as: .standard))
        let c = try Configuration.parse(["serve"]).applyingSavedCapture(settings)
        XCTAssertEqual(c.tuning.environment, ["DDC_EV=-2", "DDC_FOCUS=0.0", "DDC_WB=5"])
        XCTAssertTrue(try ScrcpyVideoOptions.arguments(c, session: ScrcpySessionID(1)).contains("cleanup=false"))
        XCTAssertTrue(try Configuration.parse(["serve", "--facing", "front"]).applyingSavedCapture(settings).tuning.environment.isEmpty)
        XCTAssertFalse(CameraTuning(focus: .nan).isValid)
        XCTAssertFalse(CameraTuning(whiteBalance: 9).isValid)
        XCTAssertFalse(CameraTuning(exposureSteps: Int.max).isValid)
    }
}
