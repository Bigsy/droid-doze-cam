import Foundation
import CoreMediaIO
import DroidDozeCamCore

@main
struct ExtensionMain {
    static func main() {
        // Relaunched while a newer build takes over: exit before macOS connects anything to this one.
        if CameraHandover.isRequested(ofBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) { exit(0) }
        let provider = CameraProvider()
        CMIOExtensionProvider.startService(provider: provider.provider)
        withExtendedLifetime(provider) { CFRunLoopRun() }
    }
}
