#if os(macOS)
import Foundation
import notify

/// Lets the app ask an older camera extension to exit before macOS replaces it.
///
/// macOS stops the old extension and starts the new one about 3 ms later. If the old process has not finished
/// exiting, launchd refuses the new one ("Operation already in progress"), macOS still lists it as enabled and
/// never starts it, and the camera is gone until the Mac restarts. Waiting for the old process to exit by itself
/// does not work: Control Center and other parts of macOS keep it open.
///
/// The request is the replacement's build number, held as the state of a Darwin notification. An older extension
/// that is relaunched during the handover reads it at startup and exits again. The state disappears with the app.
public enum CameraHandover {
    static let notification = "com.hedworth.usbwakecam.camera.handover"

    /// Build numbers are timestamps. One with dots does not fit the notification's state, so it never matches.
    static func number(_ build: String?) -> UInt64? { build.flatMap { UInt64($0) } }

    static func shouldStepAside(build: String?, for replacement: UInt64) -> Bool {
        guard let own = number(build) else { return false }
        return own < replacement
    }

    /// For an extension that is starting: whether a newer build is about to replace it.
    public static func isRequested(ofBuild build: String?) -> Bool {
        var token = NOTIFY_TOKEN_INVALID
        guard notify_register_check(notification, &token) == NOTIFY_STATUS_OK else { return false }
        defer { notify_cancel(token) }
        return shouldStepAside(build: build, for: state(token))
    }

    fileprivate static func state(_ token: Int32) -> UInt64 {
        var value: UInt64 = 0
        return notify_get_state(token, &value) == NOTIFY_STATUS_OK ? value : 0
    }
}

/// Held by a running extension. `stepAside` is called on `queue` when a newer build asks to replace it.
public final class CameraHandoverObserver {
    private var token = NOTIFY_TOKEN_INVALID
    public init(build: String?, queue: DispatchQueue, stepAside: @escaping () -> Void) {
        notify_register_dispatch(CameraHandover.notification, &token, queue) { token in
            if CameraHandover.shouldStepAside(build: build, for: CameraHandover.state(token)) { stepAside() }
        }
    }
    deinit { if token != NOTIFY_TOKEN_INVALID { notify_cancel(token) } }
}

/// Held by the app while it replaces the extension; older extensions stay away until it is released.
public final class CameraHandoverRequest {
    private var token = NOTIFY_TOKEN_INVALID
    /// nil when `replacement` cannot be expressed or the request cannot be posted.
    public init?(replacement: String) {
        guard let number = CameraHandover.number(replacement),
              notify_register_check(CameraHandover.notification, &token) == NOTIFY_STATUS_OK,
              notify_set_state(token, number) == NOTIFY_STATUS_OK,
              notify_post(CameraHandover.notification) == NOTIFY_STATUS_OK else { return nil }
    }
    deinit {
        guard token != NOTIFY_TOKEN_INVALID else { return }
        notify_set_state(token, 0)
        notify_cancel(token)
    }
}
#endif
