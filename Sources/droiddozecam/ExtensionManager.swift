import Foundation
import Darwin
import SystemExtensions
import DroidDozeCamCore

/// The camera extension processes macOS is running now, by the build each one runs.
enum RunningCameraExtension {
    static func builds(identifier: String) -> [String] {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var builds: [String] = []
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let executable = String(cString: path)
            guard executable.contains("/\(identifier).systemextension/Contents/MacOS/") else { continue }
            let bundle = URL(fileURLWithPath: executable).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            builds.append(Bundle(url: bundle)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")
        }
        return builds
    }
}

struct CameraExtensionStillRunning: LocalizedError {
    let build: String
    var errorDescription: String? {
        "The previous camera extension (build \(build)) is still running, and replacing it now can leave Mac apps without the \(Constants.cameraName) camera until the Mac restarts. To replace it anyway, run droiddozecam install-extension --force and restart the Mac if the camera is missing."
    }
}

/// Completes with 0 when the request is done, 2 when the Mac must restart to finish it and 1 when it failed.
final class ExtensionManager: NSObject, OSSystemExtensionRequestDelegate {
    var onNeedsUserApproval: (() -> Void)?
    private var request: OSSystemExtensionRequest?
    private var handover: CameraHandoverRequest?
    private let completion: (Int32) -> Void
    private let activate: Bool
    private let force: Bool
    init(activate: Bool, force: Bool = false, completion: @escaping (Int32) -> Void) {
        self.activate = activate; self.force = force; self.completion = completion
    }
    /// The build `running` still reports after `timeout`, or nil once it has reported none for `settle` seconds.
    /// macOS can relaunch an extension that has just exited, so one clear reading is not enough.
    static func waitForExit(timeout: Double = 3, settle: Double = 0.3, running: () -> String?) async -> String? {
        let start = ProcessInfo.processInfo.systemUptime
        var goneSince: Double?
        while true {
            let build = running(), now = ProcessInfo.processInfo.systemUptime
            if let build {
                goneSince = nil
                if now - start >= timeout { return build }
            } else {
                let since = goneSince ?? now
                goneSince = since
                if now - since >= settle { return nil }
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
    /// Throws `CameraExtensionStillRunning` when an older extension does not step aside, unless forced.
    func submit() async throws {
        let bundle = Bundle.main
        guard bundle.bundleURL.path.hasPrefix("/Applications/"), bundle.bundleURL.pathExtension == "app" else {
            throw DroidDozeCamError.message("System extension requests must originate from /Applications/DroidDozeCam.app. Install the built app first; invoke its bundled CLI, not .build/release/droiddozecam.")
        }
        let directory = bundle.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions")
        let extensions = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys:nil).filter { $0.pathExtension == "systemextension" }
        guard extensions.count == 1, let bundled = Bundle(url:extensions[0]), let identifier = bundled.bundleIdentifier else { throw DroidDozeCamError.message("The app must contain exactly one valid camera system extension.") }
        // See CameraHandover for why the old process must be gone first. Extensions up to 0.1.3 do not step aside.
        if activate, let build = bundled.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            let older = { RunningCameraExtension.builds(identifier: identifier).first { $0 != build } }
            if older() != nil {
                handover = CameraHandoverRequest(replacement: build)
                if let running = await Self.waitForExit(running: older), !force {
                    handover = nil
                    throw CameraExtensionStillRunning(build: running)
                }
            }
        }
        let r = activate ? OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier:identifier, queue:.main) : OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier:identifier, queue:.main)
        r.delegate = self; request = r
        OSSystemExtensionManager.shared.submitRequest(r)
    }
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        onNeedsUserApproval?()
        log("macOS requires your approval. Follow its notification and enable the DroidDozeCam camera extension in System Settings. The exact location depends on your macOS version (Privacy & Security / Login Items & Extensions / Camera Extensions).")
    }
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        log("Replacing camera extension \(existing.bundleShortVersion) with \(replacement.bundleShortVersion).")
        return .replace
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard result == .completed else {
            log("macOS accepted the request, but requires a restart to finish. Do not remove the host app until deactivation completes.")
            finish(2); return
        }
        guard activate else { print("Camera extension deactivated."); finish(0); return }
        // macOS reports success even when it could not start the extension.
        Task.detached { [self] in
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while !CameraSetup.cameraVisible() {
                guard ProcessInfo.processInfo.systemUptime < deadline else {
                    log("The camera extension is activated, but macOS has not started it. Restart your Mac to finish.")
                    finish(2); return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            print("Camera extension activated.")
            finish(0)
        }
    }
    private func finish(_ code: Int32) {
        DispatchQueue.main.async { [self] in handover = nil; completion(code) }
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        log("Extension request failed: \(error.localizedDescription). Check signing, provisioning profiles, Team ID, approval and /Applications placement. See docs/SIGNING.md. SIP must remain enabled.")
        finish(1)
    }
}
