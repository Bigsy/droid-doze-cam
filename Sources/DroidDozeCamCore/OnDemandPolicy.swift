import Foundation

/// When `serve` starts and stops USB capture. It holds no ADB or CMIO state, so its rules are testable.
public struct OnDemandPolicy {
    public enum Action: Equatable {
        case start
        case stop(String)
        /// The session ended because the Mac app closed the camera.
        case sleepPhoneScreen
    }
    private enum StopReason { case cameraClosed, settingsChanged }
    public static let retryDelay = 2.0
    public private(set) var hasSession = false
    public private(set) var pinnedSerial: String?
    private var stopReason: StopReason?
    private var activeSettings: CameraCaptureSettings?
    private var activeFPS = 0
    private var activeSize = VideoSize.hd
    private var nextAttempt = 0.0

    public init() {}

    /// A call can span several capture sessions. Only a confirmed last viewer
    /// closing the camera releases the phone, even across pause and retry.
    public mutating func wantsCapture(demand: Bool?, paused: Bool) -> Bool {
        if demand == false { pinnedSerial = nil }
        return demand == true && !paused
    }

    public func selectPhone(_ devices: [ADBDevice], known: [String]) throws -> ADBDevice {
        guard let pinnedSerial else { return try ADBDevice.select(devices, known: known) }
        guard known.isEmpty || known.contains(pinnedSerial) else {
            throw DroidDozeCamError.message("The phone in use is no longer set up. Close the call before switching phones.")
        }
        return try ADBDevice.select(devices, serial: pinnedSerial)
    }

    /// `sessionFinished` reports that the current session's capture thread has exited. `requestedFPS` and
    /// `requestedSize` are what the Mac app takes, nil when unknown.
    public mutating func update(now: Double, wanted: Bool, desired: CameraCaptureSettings, requestedFPS: Double? = nil,
                                requestedSize: VideoSize? = nil, sessionFinished: Bool) -> [Action] {
        var actions: [Action] = []
        if hasSession && sessionFinished {
            if stopReason == .cameraClosed { actions.append(.sleepPhoneScreen) }
            // A session that ended without being stopped failed; give the phone a moment before retrying.
            else if stopReason == nil { nextAttempt = now + Self.retryDelay }
            hasSession = false; stopReason = nil; activeSettings = nil
        }
        if hasSession {
            if !wanted && stopReason != .cameraClosed {
                if stopReason == nil { actions.append(.stop("Mac camera closed; stopping USB capture.")) }
                stopReason = .cameraClosed
            } else if wanted && stopReason == nil && activeSettings != desired {
                stopReason = .settingsChanged
                actions.append(.stop("Capture settings changed; restarting the USB stream."))
            } else if wanted && stopReason == nil, let requestedFPS, desired.matching(requestedFPS: requestedFPS).fps > activeFPS {
                // A slower app needs no restart: the camera extension already drops the extra frames.
                stopReason = .settingsChanged
                actions.append(.stop("The Mac app asked for \(Int(requestedFPS.rounded())) fps; restarting the USB stream."))
            } else if wanted && stopReason == nil, let requestedSize, requestedSize.width > activeSize.width,
                      desired.outputSize(requested: requestedSize).width > activeSize.width {
                // A smaller app needs no restart: the camera extension scales the picture down.
                stopReason = .settingsChanged
                actions.append(.stop("The Mac app asked for \(requestedSize); restarting the USB stream."))
            }
        } else if wanted && now >= nextAttempt {
            actions.append(.start)
        }
        return actions
    }

    /// `fps` is the rate the phone was asked for and `outputSize` the size sent to Mac apps, when they differ
    /// from the saved settings.
    public mutating func started(_ settings: CameraCaptureSettings, fps: Int? = nil, outputSize: VideoSize? = nil, serial: String? = nil) {
        pinnedSerial = serial
        hasSession = true; activeSettings = settings; activeFPS = fps ?? settings.fps; activeSize = outputSize ?? settings.size
    }
    public mutating func startFailed(now: Double) { nextAttempt = now + Self.retryDelay }

    /// The running session's settings while a change can still be applied to it; nil once it is stopping.
    public var adjustableSettings: CameraCaptureSettings? { hasSession && stopReason == nil ? activeSettings : nil }
    /// The running session took `settings` over its control channel, so they need no restart.
    public mutating func adjusted(to settings: CameraCaptureSettings) {
        if hasSession && stopReason == nil { activeSettings = settings }
    }
}
