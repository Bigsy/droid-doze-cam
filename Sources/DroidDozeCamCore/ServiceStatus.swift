import Foundation

/// The menu and the service run independently, including after login.
public struct CameraPause {
    private let url: URL
    public init(directory: URL) { url = directory.appendingPathComponent("camera-paused") }
    public var isPaused: Bool { FileManager.default.fileExists(atPath: url.path) }
    public func set(_ paused: Bool) throws {
        if paused {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data().write(to: url, options: .atomic)
        } else if isPaused {
            try FileManager.default.removeItem(at: url)
        }
    }
}

public struct StreamDiagnostics: Codable, Sendable, Equatable {
    public let inputFPS: Double
    public let outputFPS: Double?
    public let dropped: UInt64
    public let decoder: String
    public let source: String
    public let fallback: Bool

    public init(seconds: Double, received: UInt64, sent: UInt64?, previousSent: UInt64?,
                dropped: UInt64, decoder: String, source: String, fallback: Bool) {
        inputFPS = Double(received) / seconds
        if let sent, let previousSent, sent >= previousSent {
            outputFPS = Double(sent - previousSent) / seconds
        } else { outputFPS = nil }
        self.dropped = dropped
        self.decoder = decoder
        self.source = source
        self.fallback = fallback
    }
}

/// What the login service is doing. `serve` writes it; the menu bar app shows it.
public struct ServiceStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case idle, paused, pausedInUse, extensionUnavailable, starting, streaming, reconnecting, problem
        public var blocksUpdate: Bool {
            switch self {
            case .idle, .extensionUnavailable, .paused: return false
            case .pausedInUse, .starting, .streaming, .reconnecting, .problem: return true
            }
        }
    }
    public let state: State
    /// The phone in use, or why it is unavailable.
    public let detail: String
    /// The serial of the phone in use, so Settings and the menu change that phone's camera choices.
    public let diagnostics: StreamDiagnostics?
    public let serial: String?
    /// A status left by a process that has exited is stale.
    public let pid: Int32

    public init(state: State, detail: String, serial: String? = nil, diagnostics: StreamDiagnostics? = nil,
                pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.diagnostics = diagnostics
        self.state = state; self.detail = detail; self.serial = serial; self.pid = pid
    }
}

public struct ServiceStatusFile: Sendable {
    public let url: URL

    public init(directory: URL) {
        url = directory.appendingPathComponent("service-status.json", isDirectory: false)
    }

    public func publish(_ status: ServiceStatus) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(status).write(to: url, options: .atomic)
    }

    public func read() -> ServiceStatus? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ServiceStatus.self, from: data)
    }

    /// Leaves another process's status alone, such as a second `serve` that exits early.
    public func remove(ownedBy pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        if read()?.pid == pid { try? FileManager.default.removeItem(at: url) }
    }
}
