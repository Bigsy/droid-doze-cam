import Foundation

enum CameraExtensionState: Equatable, Sendable {
    case available, approvalRequired, restartRequired, unavailable

    static func inspect(visible: Bool, listing: String, identifier: String) -> Self {
        if visible { return .available }
        let states = listing.split(separator: "\n").filter {
            $0.split(whereSeparator: { $0.isWhitespace }).contains(Substring(identifier))
        }
        if states.contains(where: { $0.contains("[activated waiting for user]") }) { return .approvalRequired }
        if states.contains(where: { $0.contains("[activated waiting for reboot]") }) { return .restartRequired }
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
