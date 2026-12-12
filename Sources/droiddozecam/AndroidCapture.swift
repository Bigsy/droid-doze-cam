import Foundation
import CoreVideo
import CryptoKit
import DroidDozeCamCore

struct AndroidTools {
    static let savedADBPathKey = "setup.adbPath"
    /// The device answered and has no camera the server can open, such as a tablet without one.
    static let noCameras = DroidDozeCamError.message("Android reported no selectable cameras.")
    let adb: String
    init(_ c: Configuration) throws {
        if let explicit = c.adbPath {
            adb = try ProcessRunner.executable("adb", override: explicit)
        } else if let saved = UserDefaults.standard.string(forKey: Self.savedADBPathKey),
                  FileManager.default.isExecutableFile(atPath: saved) {
            adb = saved
        } else {
            adb = try ProcessRunner.executable("adb")
        }
    }
    func devices(cancellation: Cancellation? = nil) throws -> [ADBDevice] { ADBDevice.parse(try ProcessRunner.run(adb,["devices","-l"],cancellation:cancellation).text) }
    /// Without a serial, lists the cameras of the only authorized USB phone.
    func cameras(serial: String? = nil, serverOverride: String? = nil, cancellation: Cancellation? = nil) throws -> (device: ADBDevice, cameras: [AndroidCameraInfo], encoders: [AndroidVideoEncoder]) {
        let device = try ADBDevice.select(devices(cancellation: cancellation), serial: serial)
        var configuration = Configuration()
        configuration.serverPath = serverOverride
        let server = try Self.serverPath(configuration)
        let remote = "/data/local/tmp/droiddozecam-list-\(UUID().uuidString).jar"
        let prefix = ["-s", device.serial]
        _ = try ProcessRunner.run(adb, prefix + ["push", server, remote], timeout: 20, cancellation: cancellation)
        defer { _ = try? ProcessRunner.run(adb, prefix + ["shell", "rm", "-f", remote], timeout: 3, allowFailure: true) }
        func list(_ classPath: String) throws -> String {
            try ProcessRunner.run(adb, prefix + ["shell", "CLASSPATH=\(classPath)", "app_process", "/",
                "com.genymobile.scrcpy.Server", Constants.scrcpyVersion, "list_cameras=true", "list_camera_sizes=true",
                "list_encoders=true", "audio=false"], timeout: 20, cancellation: cancellation).text
        }
        let output: String
        if let controls = try Self.controlsPath() {
            let overlay = remote + ".controls.jar"
            defer { _ = try? ProcessRunner.run(adb, prefix + ["shell", "rm", "-f", overlay], timeout: 3, allowFailure: true) }
            do {
                _ = try ProcessRunner.run(adb, prefix + ["push", controls, overlay], timeout: 10, cancellation: cancellation)
                output = try list("\(overlay):\(remote)")
            } catch {
                if cancellation?.isCancelled == true { throw error }
                log("Extra camera controls unavailable. Listing standard modes.")
                output = try list(remote)
            }
        } else { output = try list(remote) }
        let cameras = AndroidCameraInfo.parse(output)
        guard !cameras.isEmpty else { throw Self.noCameras }
        return (device, cameras, AndroidVideoEncoder.parse(output))
    }
    static func controlsPath() throws -> String? {
        guard let url = Bundle.main.url(forResource: "camera-controls", withExtension: "jar") else { return nil }
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == Constants.controlsSHA256 else {
            throw DroidDozeCamError.message("Camera controls checksum mismatch. Reinstall DroidDozeCam.")
        }
        return url.path
    }

    static func serverPath(_ c: Configuration) throws -> String {
        var candidates: [String] = []
        if let path = c.serverPath { candidates = [(path as NSString).expandingTildeInPath] }
        else {
            if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent("scrcpy-server-v\(Constants.scrcpyVersion)").path) }
            candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/DroidDozeCam/scrcpy-server-v\(Constants.scrcpyVersion)").path)
        }
        guard let path = candidates.first(where:{FileManager.default.fileExists(atPath:$0)}) else {
            throw DroidDozeCamError.message("Pinned scrcpy server \(Constants.scrcpyVersion) is missing. Run scripts/setup-android.sh from the source package.")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath:path)
        guard let byteCount = attributes[.size] as? NSNumber, (1...4_194_304).contains(byteCount.intValue) else { throw DroidDozeCamError.message("Invalid scrcpy server file size.") }
        let data = try Data(contentsOf:URL(fileURLWithPath:path),options:.mappedIfSafe)
        let digest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        guard digest == Constants.scrcpySHA256 else { throw DroidDozeCamError.message("scrcpy server SHA-256 mismatch. Only the pinned official \(Constants.scrcpyVersion) server is accepted.") }
        return path
    }
}

/// Phone zoom and torch for one capture session. The login service changes them here; a running Android
/// capture sends them over scrcpy's control channel, and a reconnect starts from the latest values.
final class LiveCameraControl: @unchecked Sendable {
    private static let historyLock = NSLock()
    private static var history = ControlChannelHistory()
    /// The control channel repeatedly gave no video on this phone, so captures start without it until the service restarts.
    static func isDisabled(for serial: String) -> Bool {
        historyLock.lock(); defer { historyLock.unlock() }
        return history.skips(serial)
    }
    static func recordFailure(for serial: String) {
        historyLock.lock(); defer { historyLock.unlock() }
        if history.recordFailure(serial) {
            log("Live zoom and torch are unavailable on this phone; changing them restarts capture.")
        }
    }
    static func recordSuccess(for serial: String) {
        historyLock.lock(); defer { historyLock.unlock() }
        history.recordSuccess(serial)
    }

    private let lock = NSLock()
    private var zoom: Double
    private var torch: Bool
    private var connection: USBConnection?
    /// What the phone has now. Zoom messages move in steps, so this can differ slightly from `zoom`.
    private var phoneZoom: Float = 1
    private var phoneTorch = false

    init(zoom: Double, torch: Bool) { self.zoom = zoom; self.torch = torch }

    var values: (zoom: Double, torch: Bool) { lock.lock(); defer { lock.unlock() }; return (zoom, torch) }

    /// The phone is streaming with `zoom` and `torch` and takes changes on `connection`. The server drops
    /// messages that arrive before its camera session exists, so attach only once video flows.
    func attach(_ connection: USBConnection, zoom: Double, torch: Bool) {
        lock.lock(); defer { lock.unlock() }
        self.connection = connection; phoneZoom = Float(zoom); phoneTorch = torch
    }
    func detach() { lock.lock(); connection = nil; lock.unlock() }

    /// False when there is no control channel or the write failed; the caller then restarts capture.
    func set(zoom: Double, torch: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let connection else { return false }
        var message = Data()
        if torch != phoneTorch { message += ScrcpyCameraControl.torch(torch) }
        let plan = ScrcpyCameraControl.zoomPlan(from: phoneZoom, to: zoom)
        for _ in 0..<plan.steps { message += plan.zoomIn ? ScrcpyCameraControl.zoomIn : ScrcpyCameraControl.zoomOut }
        do { if !message.isEmpty { try connection.write(message) } }
        catch {
            // The server stops capture when its control channel breaks.
            self.connection = nil
            log("Live camera control failed: \(error.localizedDescription)")
            return false
        }
        var changes: [String] = []
        if plan.steps > 0 { changes.append(String(format: "zoom %.2f×", plan.result)) }
        if torch != phoneTorch { changes.append(torch ? "torch on" : "torch off") }
        if !changes.isEmpty { log("Changed on the running capture: \(changes.joined(separator: ", ")).") }
        self.zoom = zoom; self.torch = torch; phoneZoom = plan.result; phoneTorch = torch
        return true
    }
}

/// Receives a resolved configuration; keep device and server checks here for reconnects.
final class AndroidCapture: CaptureSource {
    private enum Stage { case connected, streaming }
    private let control: LiveCameraControl?
    struct VideoInfo {
        let source: String
        let decoder: String
        let fallback: Bool
    }
    private let videoInfo: LatestValue<VideoInfo>
    private struct StartupFailure: Error {
        let cause: Error
    }
    init(control: LiveCameraControl?, videoInfo: LatestValue<VideoInfo>) {
        self.control = control
        self.videoInfo = videoInfo
    }

    func run(configuration original: Configuration, cancellation: Cancellation, onFrame: @escaping (CVPixelBuffer) -> Void) throws {
        var c = original
        // Zoom and torch may have changed on the running capture; a reconnect starts from them.
        if let values = control?.values { c.cameraZoom = values.zoom; c.cameraTorch = values.torch }
        let attempts = control == nil ? [c] : c.cameraAttempts
        for (index, attempt) in attempts.enumerated() {
            if cancellation.isCancelled { return }
            if index > 0 {
                log("Retrying the same camera at \(attempt.androidSize ?? attempt.size), \(attempt.fps) fps.")
            }
            do {
                return try start(attempt, fallback: index > 0, cancellation: cancellation, onFrame: onFrame)
            } catch let failure as StartupFailure {
                if index == attempts.count - 1 || cancellation.isCancelled { throw failure.cause }
                log("Camera mode failed before the first frame: \(failure.cause.localizedDescription)")
            }
        }
    }

    private func start(_ c: Configuration, fallback: Bool, cancellation: Cancellation,
                       onFrame: @escaping (CVPixelBuffer) -> Void) throws {
        let channel = c.serial.map { LiveCameraControl.isDisabled(for: $0) } == true ? nil : control
        var connected = false, streamed = false
        func attempt(_ channel: LiveCameraControl?) throws {
            connected = false
            do {
                try stream(c, control: channel, fallback: fallback, cancellation: cancellation, onFrame: onFrame) { stage in
                    if stage == .connected { connected = true; return }
                    streamed = true
                    if let serial = c.serial {
                        if channel != nil { LiveCameraControl.recordSuccess(for: serial) }
                        else if self.control != nil && !LiveCameraControl.isDisabled(for: serial) {
                            LiveCameraControl.recordFailure(for: serial)
                        }
                    }
                }
            } catch {
                // Only retry a mode when the server answered and never produced a decoded frame.
                guard connected, !streamed, !cancellation.isCancelled else { throw error }
                throw StartupFailure(cause: error)
            }
        }
        do { try attempt(channel) }
        catch is StartupFailure where channel != nil {
            log("No video with live camera controls. Retrying without them.")
            try attempt(nil)
        }
    }

    private func stream(_ c: Configuration, control: LiveCameraControl?, fallback: Bool, cancellation: Cancellation,
                        onFrame: @escaping (CVPixelBuffer) -> Void, onStage: (Stage) -> Void = { _ in }) throws {
        let tools = try AndroidTools(c), selected = try ADBDevice.select(tools.devices(cancellation:cancellation),serial:c.serial)
        let prefix = ["-s",selected.serial]
        let server = try AndroidTools.serverPath(c)
        let sessionID = try ScrcpySessionID(UInt32.random(in:1...0x7fffffff))
        let scid = sessionID.hex
        let remote = "/data/local/tmp/droiddozecam-\(scid).jar"
        _ = try ProcessRunner.run(tools.adb,prefix+["push",server,remote],timeout:30,cancellation:cancellation)
        defer { _ = try? ProcessRunner.run(tools.adb,prefix+["shell","rm","-f",remote],timeout:3,allowFailure:true) }
        let overlay = remote + ".controls.jar"
        let environment = c.fps <= 60 ? c.tuning.environment : []
        var classPath = remote
        defer {
            if !environment.isEmpty {
                _ = try? ProcessRunner.run(tools.adb, prefix + ["shell", "rm", "-f", overlay], timeout: 3, allowFailure: true)
            }
        }
        if !environment.isEmpty {
            guard let controls = try AndroidTools.controlsPath() else {
                throw DroidDozeCamError.message("Camera controls are missing. Reinstall DroidDozeCam or reset lens settings.")
            }
            _ = try ProcessRunner.run(tools.adb, prefix + ["push", controls, overlay], timeout: 10, cancellation: cancellation)
            classPath = "\(overlay):\(remote)"
        }
        let portText = try ProcessRunner.run(tools.adb,prefix+["forward","tcp:0","localabstract:\(sessionID.socketName)"],cancellation:cancellation).text
        guard let line = portText.split(whereSeparator:\.isNewline).last, let port = UInt16(line), port > 0 else { throw DroidDozeCamError.message("ADB did not return a valid local port: \(portText)") }
        defer { _ = try? ProcessRunner.run(tools.adb,prefix+["forward","--remove","tcp:\(port)"],timeout:3,allowFailure:true) }
        let options = try ScrcpyVideoOptions.arguments(c, session: sessionID, control: control != nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath:tools.adb)
        // Options contain only locally validated values. No user-provided shell program is executed.
        process.arguments = prefix + ["shell"] + environment + ["CLASSPATH=\(classPath)","app_process","/","com.genymobile.scrcpy.Server",Constants.scrcpyVersion]+options
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.standardError; process.standardError = FileHandle.standardError
        try process.run()
        defer { ProcessRunner.stop(process) }
        var connected: USBConnection?
        let deadline = ProcessInfo.processInfo.systemUptime+20
        while !cancellation.isCancelled && ProcessInfo.processInfo.systemUptime < deadline && process.isRunning {
            do {
                let candidate = try USBConnection(port:port,cancellation:cancellation)
                let dummy = try candidate.readExact(1,timeout:5)
                guard dummy.first == 0 else { throw DroidDozeCamError.message("Invalid scrcpy handshake byte.") }
                connected = candidate; break
            } catch { cancellation.sleep(0.1) }
        }
        guard let connection = connected else { throw DroidDozeCamError.message("Android camera server did not start. Check USB authorization, camera privacy toggle, Android version, and server logs above.") }
        onStage(.connected)
        // The server accepts the control channel straight after the video one, and sends no video
        // until it has. Closing the channel stops the server, so it stays open for the whole capture.
        let controlConnection = try control.map { _ in try USBConnection(port:port,cancellation:cancellation) }
        defer { control?.detach(); withExtendedLifetime(controlConnection) {} }
        _ = try StreamHeader(data: connection.readExact(4))
        var hasSession = false, streaming = false
        var decoded = false
        let decoder = H264Decoder(requireHardware: c.requireHardware) { pixel in
            decoded = true
            onFrame(pixel)
        }
        var dimensions = ""
        var epoch: Double?, lastPTS: UInt64?, skipping = false
        while !cancellation.isCancelled {
            let record = try VideoRecordHeader(data: connection.readExact(12))
            if case .session(let metadata) = record {
                dimensions = "\(metadata.width)×\(metadata.height)"
                decoded = false
                decoder.beginSession()
                epoch = nil; lastPTS = nil; skipping = false; hasSession = true
                log("USB Android \(selected.model ?? selected.serial), encoded \(metadata.width)x\(metadata.height), requested \(c.fps)fps / \(c.bitrate)bit/s.")
                continue
            }
            guard hasSession, case .packet(let header) = record else {
                throw DroidDozeCamError.message("Video packet arrived before its session metadata.")
            }
            let payload = try connection.readExact(header.size)
            if !header.isConfiguration {
                let now = ProcessInfo.processInfo.systemUptime
                let pts = Double(header.presentationTimeMicroseconds)/1_000_000
                if epoch == nil || (lastPTS != nil && header.presentationTimeMicroseconds < lastPTS!) { epoch = now-pts }
                lastPTS = header.presentationTimeMicroseconds
                let lag = now-(epoch!+pts)
                if !skipping && lag > 0.4 { skipping = true; decoder.resynchronize(); log("Decoder fell behind; dropping dependent frames until the next keyframe.") }
                if skipping {
                    if !header.isKeyFrame { continue }
                    skipping = false; epoch = now-pts
                }
            }
            try autoreleasepool { try decoder.consume(header:header,payload:payload) }
            if decoded, !dimensions.isEmpty {
                let mode = decoder.hardwareAccelerated.map { $0 ? "Hardware" : "Software" } ?? "Unknown"
                videoInfo.put(VideoInfo(source: "\(dimensions) · \(c.fps) fps requested", decoder: mode, fallback: fallback))
                dimensions = ""
            }
            if !streaming && decoded {
                streaming = true
                onStage(.streaming)
                if let control, let controlConnection { control.attach(controlConnection, zoom: c.cameraZoom, torch: c.cameraTorch) }
            }
        }
    }
}
