import Foundation

enum CameraExtensionState: Equatable, Sendable {
    case available, approvalRequired, restartRequired, unavailable

    /// `running` is whether any build of the extension has a process.
    static func inspect(visible: Bool, listing: String, identifier: String, running: Bool) -> Self {
        if visible { return .available }
        let states = listing.split(separator: "\n").filter {
            $0.split(whereSeparator: { $0.isWhitespace }).contains(Substring(identifier))
        }
        if states.contains(where: { $0.contains("[activated waiting for user]") }) { return .approvalRequired }
        if states.contains(where: { $0.contains("[activated waiting for reboot]") }) { return .restartRequired }
        // macOS enabled the extension but failed to start it, and does not try again until the Mac restarts.
        if !running, states.contains(where: { $0.contains("[activated enabled]") }) { return .restartRequired }
        return .unavailable
    }

    var detail: String {
        switch self {
        case .available: return "Available to video apps"
        case .approvalRequired: return "Enable DroidDozeCam in Camera Extensions"
        case .restartRequired: return "Restart your Mac to finish activation"
        case .unavailable: return "Not available yet"
        }
    }
}
