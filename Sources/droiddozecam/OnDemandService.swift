import Foundation
import DroidDozeCamCore

private final class CaptureSession {
    /// A progress line every two seconds made up nearly all of the log and pushed real events out of it.
    private static let statsInterval = 60.0
    let cancellation = Cancellation()
    private let stopRequest = Cancellation()
    private let finished = DispatchGroup()
    /// Why the session ended when serve did not stop it. Read only once isFinished is true.
    private(set) var failure: String?
    private let control: LiveCameraControl?

    init(configuration: Configuration, onEvent: @escaping (CaptureEvent) -> Void) {
        control = configuration.source == .android
            ? LiveCameraControl(zoom: configuration.cameraZoom, torch: configuration.cameraTorch) : nil
        finished.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { finished.leave() }
            do {
                let report = try CaptureRuntime.run(resolved: configuration, cancellation: cancellation, onEvent: onEvent,
                                                    statsInterval: Self.statsInterval, liveControl: control)
                log(String(format: "USB capture stopped after %.1fs: received=%llu processed=%llu queueDrops=%llu replaced=%llu.",
                           report.elapsedSeconds, report.received, report.processed, report.queueDrops, report.mailboxReplacements))
            } catch {
                // The runtime also cancels itself when it gives up, for example on a stalled camera sink,
                // so only a stop that serve asked for is quiet.
                if !stopRequest.isCancelled {
                    failure = error.localizedDescription
                    log("USB capture failed: \(error.localizedDescription)")
                }
            }
        }
    }

    var isFinished: Bool { finished.wait(timeout: .now()) == .success }
    /// Changes phone zoom and torch on the running capture. False when that needs a restart.
    func adjust(zoom: Double, torch: Bool) -> Bool { control?.set(zoom: zoom, torch: torch) ?? false }
    func stop() { stopRequest.cancel(); cancellation.cancel() }
    func wait() { finished.wait() }
}

/// Publishes what serve is doing for the menu bar app, skipping repeats.
private final class StatusReporter: @unchecked Sendable {
    private let file: ServiceStatusFile
    private let lock = NSLock()
    private var last: ServiceStatus?

    init(directory: URL) { file = ServiceStatusFile(directory: directory) }

    func set(_ state: ServiceStatus.State, _ detail: String = "", serial: String? = nil, diagnostics: StreamDiagnostics? = nil) {
        let status = ServiceStatus(state: state, detail: detail, serial: serial, diagnostics: diagnostics)
        lock.lock(); defer { lock.unlock() }
        if diagnostics != nil && last?.state != .streaming { return }
        guard status != last else { return }
        do { try file.publish(status); last = status } catch { log("Could not publish the service status: \(error.localizedDescription)") }
    }

    func clear() { file.remove() }
}

private enum PhoneScreen {
    /// Leave an unlocked phone alone. A lit lock screen can safely go dark again.
    static func sleepIfLocked(adb: String, serial: String) {
        let prefix = ["-s", serial, "shell"]
        guard let power = try? ProcessRunner.run(adb, prefix + ["dumpsys", "power"], timeout: 3).text,
              power.contains("mWakefulness=Awake"),
              let window = try? ProcessRunner.run(adb, prefix + ["dumpsys", "window"], timeout: 3).text,
              window.contains("mDreamingLockscreen=true") else { return }
        do {
            _ = try ProcessRunner.run(adb, prefix + ["input", "keyevent", "KEYCODE_SLEEP"], timeout: 3)
            log("Phone lock screen turned off after camera use.")
        } catch { log("Could not turn off phone lock screen: \(error.localizedDescription)") }
    }
}

/// A process's CMIO device list can miss a camera extension that was activated or replaced after the
/// process first used CMIO, so serve would never see a Mac app open the camera; a new process sees it.
/// Under the login service, serve exits while idle and launchd's KeepAlive starts a fresh one.
private struct CameraListRefresh {
    private static let database = "/Library/SystemExtensions/db.plist"
    private static let missingLimit = 30.0
    /// A camera still missing after a restart is not fixed by more restarts, so space them out.
    private static let missingRestartInterval = 600.0
    private static let lastMissingRestartKey = "service.lastMissingCameraRestart"
    private let enabled = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "com.hedworth.droiddozecam.service"
    private let stamp = Self.modified()
    private var nextCheck = 0.0
    private var missingSince: Double?

    private static func modified() -> Date? {
        try? FileManager.default.attributesOfItem(atPath: database)[.modificationDate] as? Date
    }

    /// Restarting cannot help while the extension awaits approval or is not installed.
    private static func extensionEnabled() -> Bool {
        guard let host = Bundle.main.bundleIdentifier, let data = FileManager.default.contents(atPath: database),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let extensions = plist["extensions"] as? [[String: Any]] else { return false }
        return extensions.contains { $0["identifier"] as? String == "\(host).camera" && $0["state"] as? String == "activated_enabled" }
    }

    mutating func restartReason(now: Double) -> String? {
        guard enabled, now >= nextCheck else { return nil }
        nextCheck = now + 2
        if Self.modified() != stamp { return "System extensions changed." }
        if (try? VirtualCameraWriter.findDevice()) != nil || !Self.extensionEnabled() { missingSince = nil; return nil }
        let since = missingSince ?? now
        missingSince = since
        guard now - since >= Self.missingLimit else { return nil }
        let wallClock = Date().timeIntervalSince1970
        let sinceLastRestart = wallClock - UserDefaults.standard.double(forKey: Self.lastMissingRestartKey)
        guard sinceLastRestart < 0 || sinceLastRestart >= Self.missingRestartInterval else { return nil }
        UserDefaults.standard.set(wallClock, forKey: Self.lastMissingRestartKey)
        return "The \(Constants.cameraName) camera has not been visible for \(Int(now - since))s."
    }
}

enum OnDemandService {
    private static let logPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DroidDozeCam.log").path

    static func run(_ original: Configuration, cancellation: Cancellation) throws {
        var capture = original
        capture.command = "run"
        capture.duration = nil
        let settingsStore = CameraSettingsStore()
        let loginService = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "com.hedworth.droiddozecam.service"
        // Without --serial the service follows whichever set-up phone is plugged in. Camera choices are
        // saved per phone, so they are read for the phone in use, else the one set up last.
        var phoneSerial = original.serial ?? settingsStore.knownPhones().first
        var desiredCapture = capture.applyingSavedCapture(settingsStore.readCapture(for: phoneSerial))
        var nextSettingsRead = ProcessInfo.processInfo.systemUptime + 0.5

        let demand: () -> Bool?
        let requestedFormat: () -> (fps: Double?, size: VideoSize?)
        // A development run keeps its status beside its demand file. In the shared location it replaced
        // the login service's status, which the service does not write again until its state changes.
        var statusDirectory = supportDirectory
        if let path = original.demandDirectory {
            let directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            let file = CameraDemandFile(directory: directory)
            demand = { file.current() }
            requestedFormat = { (nil, nil) }
            statusDirectory = directory
        } else {
            demand = VirtualCameraWriter.demand
            requestedFormat = VirtualCameraWriter.requestedFormat
        }
        var refresh = original.demandDirectory == nil ? CameraListRefresh() : nil
        let status = StatusReporter(directory: statusDirectory)
        let pause = CameraPause(directory: statusDirectory)
        defer { status.clear() }
        // Says which build wrote the lines that follow.
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unbundled"
        log("\(Constants.cameraName) \(Constants.version) (build \(build)) service started, PID \(ProcessInfo.processInfo.processIdentifier).")
        log("Waiting for a Mac app to use \(Constants.cameraName). The phone screen stays dark.")
        var policy = OnDemandPolicy()
        var session: CaptureSession?
        var activePhone: (adb: String, serial: String)?
        var lastWait: String?
        var nextLogCheck = 0.0
        var cameraVisible: Bool?
        while !cancellation.isCancelled {
            let now = ProcessInfo.processInfo.systemUptime
            if now >= nextSettingsRead {
                desiredCapture = capture.applyingSavedCapture(settingsStore.readCapture(for: phoneSerial))
                nextSettingsRead = now + 0.5
            }
            let reading = demand()
            if cameraVisible != (reading != nil) {
                if reading == nil {
                    log("The \(Constants.cameraName) camera is not visible. Check Settings → Setup or run droiddozecam status and droiddozecam install-extension.")
                } else if cameraVisible != nil {
                    log("The \(Constants.cameraName) camera is visible again.")
                }
                cameraVisible = reading != nil
            }
            let paused = pause.isPaused
            let wanted = policy.wantsCapture(demand: reading, paused: paused)
            let requested = wanted ? requestedFormat() : (fps: nil, size: nil)
            var finished: CaptureSession?
            if let running = session, running.isFinished { finished = running; session = nil }
            if wanted, let failure = finished?.failure { status.set(.problem, failure, serial: policy.pinnedSerial) }
            // Phone zoom and torch change on the running capture when it has a control channel;
            // otherwise the policy below restarts capture for them, as for any other setting.
            let target = desiredCapture.captureSettings
            if wanted, let running = session, let active = policy.adjustableSettings, active != target,
               active.sameExceptCameraControls(as: target), running.adjust(zoom: target.cameraZoom, torch: target.cameraTorch) {
                policy.adjusted(to: target)
            }
            for action in policy.update(now: now, wanted: wanted, desired: desiredCapture.captureSettings,
                                        requestedFPS: requested.fps, requestedSize: requested.size, sessionFinished: finished != nil) {
                switch action {
                case .stop(let reason):
                    log(reason)
                    session?.stop()
                case .sleepPhoneScreen:
                    if let phone = activePhone { PhoneScreen.sleepIfLocked(adb: phone.adb, serial: phone.serial) }
                case .start:
                    do {
                        var chosen: ADBDevice?
                        if capture.source == .android && original.serial == nil {
                            let known = settingsStore.knownPhones()
                            // Run by hand, serve uses the only authorized phone. The login service needs
                            // its list: without one it would capture from any phone that is plugged in.
                            if known.isEmpty && loginService {
                                throw DroidDozeCamError.message("No phone has been set up. Open Settings, then Setup, and choose Set Up Camera.")
                            }
                            let devices = try AndroidTools(capture).devices(cancellation: cancellation)
                            let phone = try policy.selectPhone(devices, known: known)
                            chosen = phone
                            if phone.serial != phoneSerial {
                                phoneSerial = phone.serial
                                desiredCapture = capture.applyingSavedCapture(settingsStore.readCapture(for: phoneSerial))
                            }
                        }
                        var matched = desiredCapture
                        matched.serial = chosen?.serial ?? matched.serial
                        matched.fps = desiredCapture.captureSettings.matching(requestedFPS: requested.fps).fps
                        let outputSize = desiredCapture.captureSettings.outputSize(requested: requested.size)
                        matched.outputSize = outputSize
                        let (selected, device) = try CaptureRuntime.resolvePhone(matched, cancellation: cancellation, preselected: chosen)
                        // Device discovery may have taken seconds.
                        guard !cancellation.isCancelled, !pause.isPaused, demand() == true else { break }
                        let phone: String
                        if selected.source == .test {
                            phone = "Test pattern"
                            activePhone = nil
                            log("Mac camera opened; starting the test pattern.")
                        } else {
                            guard let serial = selected.serial else { throw DroidDozeCamError.message("Choose an authorized USB Android phone.") }
                            let tools = try AndroidTools(selected)
                            phone = device?.model ?? serial
                            let matches = (matched.fps == desiredCapture.fps ? [] : ["\(matched.fps) fps"])
                                + (outputSize == desiredCapture.size ? [] : ["\(outputSize) output"])
                            let match = matches.isEmpty ? "" : " with \(matches.joined(separator: " and ")) to match the app"
                            log("Mac camera opened; starting USB capture from \(serial)\(match).")
                            activePhone = (tools.adb, serial)
                        }
                        let serial = selected.serial
                        status.set(.starting, phone, serial: serial)
                        lastWait = nil
                        policy.started(desiredCapture.captureSettings, fps: matched.fps, outputSize: outputSize, serial: serial)
                        session = CaptureSession(configuration: selected) { event in
                            switch event {
                            case .diagnostics(let stats): status.set(.streaming, phone, serial: serial, diagnostics: stats)
                            case .receiving: status.set(.streaming, phone, serial: serial)
                            case .reconnecting(let reason): status.set(.reconnecting, reason, serial: serial)
                            }
                        }
                    } catch {
                        // Repeats every two seconds while an app waits for an unplugged phone.
                        if error.localizedDescription != lastWait { log("Waiting for USB phone: \(error.localizedDescription)") }
                        lastWait = error.localizedDescription
                        status.set(.problem, error.localizedDescription, serial: policy.pinnedSerial)
                        policy.startFailed(now: ProcessInfo.processInfo.systemUptime)
                    }
                }
            }
            if !policy.hasSession {
                activePhone = nil
                if !wanted {
                    if paused { status.set(reading == true ? .pausedInUse : .paused, serial: policy.pinnedSerial) }
                    else if reading == nil { status.set(.extensionUnavailable, "Camera extension not visible. Check Settings → Setup.") }
                    else { status.set(.idle) }
                    lastWait = nil
                }
                if let reason = refresh?.restartReason(now: ProcessInfo.processInfo.systemUptime) {
                    log("\(reason) Restarting so the camera list is current.")
                    return
                }
                if now >= nextLogCheck {
                    nextLogCheck = now + 600
                    if LogRotation.rotateIfNeeded(path: logPath, limit: 5_000_000) {
                        log("Started a new log; the previous one is DroidDozeCam.log.1.")
                    }
                }
            }
            cancellation.sleep(0.2)
        }
        if let session {
            session.stop()
            session.wait()
            if let phone = activePhone { PhoneScreen.sleepIfLocked(adb: phone.adb, serial: phone.serial) }
        }
    }
}
