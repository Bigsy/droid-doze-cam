import AppKit
import DroidDozeCamCore

@MainActor
final class MenuBarApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let setup = CameraSetup()
    private let updater = AppUpdater()
    private lazy var settings = CameraSettingsWindow(setup: setup, updater: updater)
    private let updateItem = NSMenuItem(title: "Check for Updates…", action: nil, keyEquivalent: "")
    private let statusHeader = NSMenuItem()
    private let statusView = StatusMenuView()
    private let pause = CameraPause(directory: supportDirectory)
    private let pauseItem = NSMenuItem(title: "Pause Camera", action: #selector(togglePause), keyEquivalent: "")
    private let mirrorItem = NSMenuItem(title: "Mirror", action: #selector(toggleMirror), keyEquivalent: "")
    private let blurItem = NSMenuItem(title: "Blur Background", action: #selector(toggleBlur), keyEquivalent: "")
    private let torchItem = NSMenuItem(title: "Torch", action: #selector(toggleTorch), keyEquivalent: "")
    private let zoomItem = NSMenuItem()
    private let zoomLabel = NSTextField(labelWithString: "Zoom")
    private let zoomControl = CameraZoomControl(frame: NSRect(x: 72, y: 3, width: 216, height: 24))
    private let cameraItem = NSMenuItem(title: "Switch Front/Back Camera", action: #selector(switchCamera), keyEquivalent: "")
    private let store = CameraSettingsStore()
    /// The phone whose torch and zoom the menu shows. Finding the plugged-in phone lists USB devices,
    /// so it is refreshed in the background each time the menu opens.
    private var menuPhone = CameraSetup.knownPhones.first
    private let statusFile = ServiceStatusFile(directory: supportDirectory)
    private var statusTimer: Timer?
    /// What the menu bar shows now, as its symbol and title.
    private var shownStatus: (symbol: String, title: String)?

    override init() {
        super.init()
        let menu = NSMenu()
        statusHeader.view = statusView
        menu.addItem(statusHeader)
        menu.addItem(.separator())
        pauseItem.target = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        // Zoom is a slider in the menu, so the picture can be watched while it is dragged.
        let zoomRow = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        zoomLabel.font = .menuFont(ofSize: 0)
        zoomLabel.frame = NSRect(x: 21, y: 6, width: 48, height: 18)
        zoomControl.showReadoutOnly()
        zoomControl.target = self
        zoomControl.action = #selector(zoomChanged)
        zoomRow.addSubview(zoomLabel)
        zoomRow.addSubview(zoomControl)
        zoomItem.view = zoomRow
        for item in [mirrorItem, blurItem, torchItem, zoomItem, cameraItem] {
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        updateItem.target = updater
        updateItem.action = #selector(AppUpdater.checkForUpdates)
        menu.addItem(updateItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit DroidDozeCam", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        menu.delegate = self
        statusItem.menu = menu
        NSApplication.shared.delegate = self
        let timer = Timer(timeInterval: 2, target: self, selector: #selector(updateServiceStatus), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
        updateServiceStatus()
        settings.show(setupTab: setup.needsFirstRunSetup)
        updater.start()
    }

    /// Opening DroidDozeCam.app again while the menu runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings.show()
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateServiceStatus()
        let image = store.read()
        mirrorItem.state = image.mirror ? .on : .off
        blurItem.state = image.backgroundBlur ? .on : .off
        showPhoneControls()
        let status = statusFile.read()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let phone = CameraSetup.currentPhone(status)
            DispatchQueue.main.async { [weak self] in
                guard let self, phone != self.menuPhone else { return }
                self.menuPhone = phone
                self.showPhoneControls()
            }
        }
    }

    /// Torch and zoom are saved per phone and camera.
    private func showPhoneControls() {
        let saved = store.readCapture(for: menuPhone)
        torchItem.state = saved.cameraTorch ? .on : .off
        // macOS 27 indents titles past a tick column only while something is ticked.
        if #available(macOS 27, *) {
            zoomLabel.frame.origin.x = [mirrorItem, blurItem, torchItem].contains { $0.state == .on } ? 27 : 14
        }
        let range = settings.phoneZoomRange(for: menuPhone, saved: saved)
        zoomControl.configure(minimum: range.lowerBound, maximum: range.upperBound, selected: saved.cameraZoom)
        zoomControl.isEnabled = menuPhone != nil
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === updateItem { return updater.canCheck }
        return menuItem !== torchItem || menuPhone != nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard updater.isInstalling else { return .terminateNow }
        do { try updater.maintenance.prepare(); return .terminateNow }
        catch {
            let alert = NSAlert()
            alert.messageText = "Update paused"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return .terminateCancel
        }
    }

    @objc private func toggleMirror() { writeImage(mirror: !store.read().mirror) }
    @objc private func toggleBlur() { writeImage(backgroundBlur: !store.read().backgroundBlur) }

    /// The running picture takes these within half a second.
    private func writeImage(mirror: Bool? = nil, backgroundBlur: Bool? = nil) {
        let old = store.read()
        store.write(CameraTransform(rotation: old.rotation, mirror: mirror ?? old.mirror, fit: old.fit, zoom: old.zoom,
                                    backgroundBlur: backgroundBlur ?? old.backgroundBlur, blurRadius: old.blurRadius))
        settings.reload()
    }

    /// A running picture takes torch and zoom without restarting; otherwise they apply when capture starts.
    @objc private func toggleTorch() { changeCapture { $0.withCameraControls(torch: !$0.cameraTorch) } }
    @objc private func zoomChanged() {
        let zoom = zoomControl.zoom
        changeCapture { $0.withCameraControls(zoom: zoom) }
    }

    /// Switching restarts capture. Source size, zoom and torch belong to a camera, so they are not carried over.
    @objc private func switchCamera() {
        changeCapture {
            CameraCaptureSettings(size: $0.size, fps: $0.fps, bitrate: $0.bitrate,
                                  facing: $0.facing == "front" ? "back" : "front", videoEncoder: $0.videoEncoder)
        }
    }

    /// Camera choices are saved per phone, and finding the plugged-in phone lists USB devices.
    private func changeCapture(_ change: @escaping @Sendable (CameraCaptureSettings) -> CameraCaptureSettings) {
        let status = statusFile.read()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let phone = CameraSetup.currentPhone(status)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.menuPhone = phone
                let changed = change(self.store.readCapture(for: phone))
                // Zoom, torch and a camera by ID are kept per phone, so they need one.
                guard changed.isSupported, phone != nil || changed.cameraID == nil else { return }
                self.store.writeCapture(changed, for: phone)
                self.settings.reload()
                self.showPhoneControls()
            }
        }
    }

    @objc private func togglePause() {
        do { try pause.set(!pause.isPaused) }
        catch { NSAlert(error: error).runModal() }
        updateServiceStatus()
    }

    @objc private func updateServiceStatus() {
        let status = statusFile.read()
        let (title, detail, symbol, tone) = describe(status)
        pauseItem.title = pause.isPaused ? "Resume Camera" : "Pause Camera"
        let stats = status.flatMap { kill($0.pid, 0) == 0 ? $0.diagnostics : nil }
        let statistics = stats.map { stats in
            let input = String(format: "%.1f", stats.inputFPS)
            let output = stats.outputFPS.map { String(format: "%.1f", $0) } ?? "-"
            return "FPS in \(input) · out \(output) · \(stats.dropped) dropped\n"
                + (stats.fallback ? "Fallback · " : "") + "\(stats.source) · \(stats.decoder) decode"
        }
        if statusView.show(symbol: symbol, tone: tone, state: title, detail: detail, statistics: statistics) {
            statusItem.menu?.itemChanged(statusHeader)
        }
        settings.showStatus(title, tone: tone)
        // Setting an image redraws the menu bar item on every display, even when it is the same image.
        if let button = statusItem.button, shownStatus.map({ $0 != (symbol, title) }) ?? true {
            shownStatus = (symbol, title)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "DroidDozeCam: \(title)")
                ?? NSImage(systemSymbolName: "video", accessibilityDescription: "DroidDozeCam")
            button.toolTip = "DroidDozeCam: \(title)"
        }
    }

    private func describe(_ status: ServiceStatus?) -> (title: String, detail: String?, symbol: String, tone: NSColor) {
        // A status left by a service that has exited is stale.
        guard let status, kill(status.pid, 0) == 0 else {
            return setup.needsFirstRunSetup
                ? ("Camera not set up", "Open Settings to set it up.", "video.slash", .systemGray)
                : ("Camera service not running", "Settings → Setup can restart it.", "video.slash", .systemOrange)
        }
        switch status.state {
        case .paused, .pausedInUse: return ("Camera paused", nil, "video.slash.fill", .systemGray)
        case .extensionUnavailable: return ("Webcam unavailable", status.detail, "exclamationmark.triangle", .systemOrange)
        case .idle: return ("Ready for a Mac app", nil, "video", .systemBlue)
        case .starting: return ("Starting \(status.detail)…", nil, "video.fill", .systemBlue)
        case .streaming: return ("Streaming from \(status.detail)", nil, "video.fill", .systemGreen)
        case .reconnecting: return ("Reconnecting to the phone…", status.detail, "video.badge.ellipsis", .systemOrange)
        case .problem: return ("Camera in use, phone unavailable", status.detail, "exclamationmark.triangle", .systemOrange)
        }
    }

    @objc private func openSettings() { settings.show() }
    @objc private func quit() { NSApplication.shared.terminate(nil) }
}

@MainActor
final class CameraSettingsWindow: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private let updater: AppUpdater
    private let automaticUpdates = NSSwitch()
    private let checkUpdates = NSButton(title: "Check for Updates…", target: nil, action: nil)
    private let updateDetail = NSTextField(wrappingLabelWithString: "")
    private struct CameraChoice {
        let title: String
        let facing: String
        let id: String?
    }
    private let store = CameraSettingsStore()
    private let setup: CameraSetup
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsLayout.width + 2 * SettingsLayout.margin, height: 600),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private struct Pane {
        let title: String
        let symbol: String
        let view: NSView
    }
    private var panes: [Pane] = []
    private var shownPane: NSView?
    private let header = SettingsCard()
    private let statusDot = NSImageView()
    private let statusTitle = NSTextField(labelWithString: "Camera")
    private let showPreview = NSSwitch()
    private let preview = SettingsPreview(frame: .zero)
    private let previewHeight: NSLayoutConstraint
    private let previewGap: NSLayoutConstraint
    private let readiness = SettingsCard()
    private let setupIcon = NSImageView()
    private let setupHeading = NSTextField(labelWithString: "Checking setup…")
    private let setupGuidance = NSTextField(wrappingLabelWithString: "")
    private let extensionSettings = NSButton(title: "Open Camera Extensions…", target: nil, action: nil)
    private let reopenPreview = NSButton(title: "Reopen App for Preview", target: nil, action: nil)
    private var setupActions: [NSButton] = []
    private var setupBusy = false
    private let setUp = NSButton(title: "Set Up Camera…", target: nil, action: nil)
    private let sizes: [VideoSize] = [.vga, .hd, .fullHD, .qhd, .ultraHD]
    /// The phone whose camera choice is shown and saved: the service's phone, else the one plugged in.
    private var activeSerial: String?
    private var availableCameras: [AndroidCameraInfo] = []
    private var availableEncoders: [AndroidVideoEncoder] = []
    private var sourceSizes: [VideoSize?] = [nil]
    private let cameraSize = NSPopUpButton(frame: .zero, pullsDown: false)
    private let encoder = NSPopUpButton(frame: .zero, pullsDown: false)
    private let exposure = NSPopUpButton(frame: .zero, pullsDown: false)
    private let focus = NSPopUpButton(frame: .zero, pullsDown: false)
    private let balance = NSPopUpButton(frame: .zero, pullsDown: false)
    private let lensDetail = NSTextField(wrappingLabelWithString: "")
    private let cameraZoom = CameraZoomControl(frame: .zero)
    private let torch = NSSwitch()
    private let capabilities = NSTextField(wrappingLabelWithString: "Connect a phone to discover camera modes and encoders.")
    private var cameraLoad: UInt64 = 0
    private var readinessCheck: UInt64 = 0
    private var cameraChoices = [
        CameraChoice(title: "Back (automatic)", facing: "back", id: nil),
        CameraChoice(title: "Front (automatic)", facing: "front", id: nil),
        CameraChoice(title: "External (automatic)", facing: "external", id: nil)
    ]
    private let resolution = NSPopUpButton(frame: .zero, pullsDown: false)
    private let frameRate = NSPopUpButton(frame: .zero, pullsDown: false)
    private let bitrate = NSPopUpButton(frame: .zero, pullsDown: false)
    private let facing = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rotation = NSPopUpButton(frame: .zero, pullsDown: false)
    private let fit = NSPopUpButton(frame: .zero, pullsDown: false)
    private let zoom = NSPopUpButton(frame: .zero, pullsDown: false)
    private let mirror = NSSwitch()
    private let backgroundBlur = NSSwitch()
    private let blurStrength = NSSlider(value: 24, minValue: Double(CameraTransform.blurRadii.lowerBound),
                                        maxValue: Double(CameraTransform.blurRadii.upperBound), target: nil, action: nil)

    init(setup: CameraSetup, updater: AppUpdater) {
        self.setup = setup
        self.updater = updater
        previewHeight = preview.heightAnchor.constraint(equalToConstant: 0)
        previewGap = preview.topAnchor.constraint(equalTo: header.bottomAnchor)
        super.init()
        window.title = "DroidDozeCam Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        setup.onStatusChanged = { [weak self] in self?.refreshReadiness() }
        preview.onCameraMissing = { [weak self] in self?.refreshReadiness() }

        for (index, title) in ["480p", "720p", "1080p", "1440p", "4K (experimental)"].enumerated() {
            resolution.addItem(withTitle: title)
            resolution.lastItem?.tag = index
        }
        for rate in CameraCaptureSettings.frameRates {
            frameRate.addItem(withTitle: rate == 120 ? "120 fps (experimental)" : "\(rate) fps")
            frameRate.lastItem?.tag = rate
        }
        for mbps in [4, 8, 12, 20, 40, 60] {
            bitrate.addItem(withTitle: "\(mbps) Mbps")
            bitrate.lastItem?.tag = mbps * 1_000_000
        }
        populateCameraChoices()
        for angle in [0, 90, 180, 270] {
            rotation.addItem(withTitle: "\(angle)° clockwise")
            rotation.lastItem?.tag = angle
        }
        fit.addItems(withTitles: ["Fit (black bars)", "Fill (crop)"])
        fit.item(at: 0)?.tag = 0
        fit.item(at: 1)?.tag = 1
        for factor in [1.0, 1.25, 1.5, 2.0, 3.0, 4.0] {
            zoom.addItem(withTitle: factor == 1 ? "1× (no crop)" : "\(factor)×")
            zoom.lastItem?.tag = Int(factor * 100)
        }

        for control in [resolution, frameRate, bitrate, facing, cameraSize, encoder, exposure, focus, balance] {
            control.target = self
            control.action = #selector(saveCapture)
        }
        cameraZoom.widthAnchor.constraint(equalToConstant: 320).isActive = true
        blurStrength.widthAnchor.constraint(equalToConstant: 220).isActive = true
        cameraZoom.target = self; cameraZoom.action = #selector(saveCapture)
        torch.target = self; torch.action = #selector(saveCapture)
        SettingsLayout.style(note: capabilities)
        blurStrength.isContinuous = true // The stream picks up the new strength within half a second.
        for control: NSControl in [rotation, fit, zoom, blurStrength] {
            control.target = self
            control.action = #selector(saveAppearance)
        }

        mirror.target = self
        mirror.action = #selector(saveAppearance)
        backgroundBlur.target = self
        backgroundBlur.action = #selector(saveAppearance)
        frameRate.toolTip = "Maximum capture rate. Calls using 30 fps or less request 30 fps from the phone. 120 fps requires a supported high-speed mode; 4K supports up to 60 fps. Reported modes are not guaranteed."
        cameraSize.toolTip = "Resolution captured on the phone before scaling to the output size. Leave Automatic selected unless you need a specific mode."
        encoder.toolTip = "Leave Automatic selected unless you need to try another H.264 encoder."
        cameraZoom.toolTip = "Zoom on the phone before encoding. Lens switching depends on the phone. Release to apply. A running picture zooms in steps of about 6%, so it can be slightly off until capture next starts."
        torch.toolTip = "Turns on the light if the selected phone camera supports it."
        addPane("Capture", symbol: "video", views: [
            SettingsHeading("Camera"),
            SettingsCard([SettingsRow("Camera", facing), SettingsRow("Source size", cameraSize),
                          SettingsRow("Camera zoom", cameraZoom), SettingsRow("Torch", torch)]),
            capabilities,
            SettingsHeading("Quality"),
            SettingsCard([SettingsRow("Output size", resolution), SettingsRow("Frame rate", frameRate),
                          SettingsRow("Bitrate", bitrate), SettingsRow("H.264 encoder", encoder)]),
            SettingsLayout.note("Saves automatically. Zoom and torch change on the running picture, zoom when released; other changes restart capture briefly.")
        ])

        SettingsLayout.style(note: lensDetail)
        let lensNote = SettingsLayout.note(
            "The phone applies these settings when capture starts. Changes briefly restart the picture. High-speed capture uses automatic controls. Focus is in diopters. Higher values focus closer.")
        let resetLens = NSButton(title: "Use Automatic Controls", target: self, action: #selector(resetTuning))
        addPane("Lens", symbol: "camera.aperture", views: [
            SettingsHeading("Phone camera"),
            SettingsCard([SettingsRow("Exposure", exposure), SettingsRow("Focus", focus), SettingsRow("White balance", balance)]),
            lensDetail, resetLens, lensNote
        ])

        addPane("Image", symbol: "photo", views: [
            SettingsHeading("Framing"),
            SettingsCard([SettingsRow("Rotation", rotation), SettingsRow("Framing", fit), SettingsRow("Mac crop", zoom),
                          SettingsRow("Mirror horizontally", mirror)]),
            SettingsLayout.note("Mac crop enlarges the received image. Camera zoom in Capture asks the phone to zoom before encoding; lens switching depends on the phone."),
            SettingsHeading("Background"),
            SettingsCard([SettingsRow("Blur background", backgroundBlur), SettingsRow("Blur strength", blurStrength)]),
            SettingsLayout.note("Background blur runs on this Mac.")
        ])

        let refresh = NSButton(title: "Refresh", target: self, action: #selector(refreshReadiness))
        setUp.target = self
        setUp.action = #selector(setUpCamera)
        let restartService = NSButton(title: "Restart Service", target: self, action: #selector(restartCameraService))
        let download = NSButton(title: "Download ADB…", target: self, action: #selector(downloadADB))
        let choose = NSButton(title: "Choose Existing…", target: self, action: #selector(chooseADB))
        let remove = NSButton(title: "Remove Camera Setup…", target: self, action: #selector(removeCameraSetup))
        setupActions = [setUp, restartService, download, choose, remove, refresh, reopenPreview]
        let setupButtons = SettingsLayout.buttons([setUp, extensionSettings, reopenPreview, refresh])
        extensionSettings.target = self
        extensionSettings.action = #selector(openExtensionSettings)
        extensionSettings.isHidden = true
        reopenPreview.target = self
        reopenPreview.action = #selector(reopenForPreview)
        reopenPreview.isHidden = true
        setupIcon.symbolConfiguration = .init(pointSize: 32, weight: .regular)
        showSetupIcon(ready: false)
        addPane("Setup", symbol: "checklist", views: [
            SettingsLayout.banner(setupIcon, title: setupHeading, detail: setupGuidance),
            readiness, setupButtons,
            SettingsHeading("Maintenance"),
            SettingsCard([
                SettingsRow("ADB on this Mac", detail: "Connects to the phone over USB", SettingsLayout.buttons([download, choose])),
                SettingsRow("Camera service", detail: "Starts when you log in", restartService),
                SettingsRow("Uninstall", detail: "Removes the service and webcam", remove)
            ])
        ])

        checkUpdates.target = updater
        checkUpdates.action = #selector(AppUpdater.checkForUpdates)
        automaticUpdates.target = self
        automaticUpdates.action = #selector(toggleAutomaticUpdates)
        let releases = NSButton(title: "GitHub Releases", target: self, action: #selector(openReleases))
        let appIcon = NSImageView()
        appIcon.image = NSApplication.shared.applicationIconImage
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        SettingsLayout.style(note: updateDetail)
        addPane("Updates", symbol: "arrow.down.circle", views: [
            SettingsLayout.banner(appIcon, title: NSTextField(labelWithString: "DroidDozeCam"),
                                  detail: NSTextField(wrappingLabelWithString: "Version \(Constants.version)")),
            SettingsCard([SettingsRow("Automatically check for updates", automaticUpdates)]),
            updateDetail, SettingsLayout.buttons([checkUpdates, releases])
        ])
        updater.onChange = { [weak self] in self?.refreshUpdates() }
        refreshUpdates()

        showPreview.target = self
        showPreview.action = #selector(togglePreview)
        showPreview.toolTip = "Shows the picture Mac apps receive. The phone camera runs while this is on."
        preview.isHidden = true
        let content = window.contentView!
        statusDot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        statusDot.symbolConfiguration = .init(pointSize: 9, weight: .regular)
        statusTitle.font = .systemFont(ofSize: 13, weight: .medium)
        statusTitle.lineBreakMode = .byTruncatingTail
        statusTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        showPreview.setAccessibilityLabel("Show preview")
        let status = SettingsLayout.buttons([statusDot, statusTitle])
        let previewSwitch = SettingsLayout.buttons([NSTextField(labelWithString: "Show preview"), showPreview])
        let bar = NSView()
        for view in [status, previewSwitch] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
            view.centerYAnchor.constraint(equalTo: bar.centerYAnchor).isActive = true
        }
        header.show([bar])
        for view: NSView in [header, preview] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            status.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            previewSwitch.leadingAnchor.constraint(greaterThanOrEqualTo: status.trailingAnchor, constant: 12),
            previewSwitch.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: SettingsLayout.margin),
            header.widthAnchor.constraint(equalToConstant: SettingsLayout.width),
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.gap),
            previewGap,
            preview.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            preview.widthAnchor.constraint(equalTo: preview.heightAnchor, multiplier: 16.0 / 9.0),
            previewHeight
        ])

        let toolbar = NSToolbar(identifier: "Settings")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconAndLabel
        window.toolbarStyle = .preference
        window.toolbar = toolbar
        select("Capture")
        window.center()
    }

    // MARK: Panes

    private static let headerHeight: CGFloat = 44
    private static let gap: CGFloat = 16

    private func addPane(_ title: String, symbol: String, views: [NSView]) {
        panes.append(Pane(title: title, symbol: symbol, view: SettingsLayout.pane(views)))
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { panes.map { .init($0.title) } }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(toolbar) }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = panes.first(where: { $0.title == identifier.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(choosePane)
        return item
    }

    @objc private func choosePane(_ item: NSToolbarItem) { select(item.itemIdentifier.rawValue) }

    /// Only the shown pane is in the window, so a hidden pane's default button cannot take Return.
    func select(_ title: String) {
        guard let pane = panes.first(where: { $0.title == title }), pane.view !== shownPane else { return }
        window.toolbar?.selectedItemIdentifier = .init(title)
        window.makeFirstResponder(nil) // Commits a zoom ratio still being typed.
        shownPane?.removeFromSuperview()
        shownPane = pane.view
        let content = window.contentView!
        content.addSubview(pane.view)
        NSLayoutConstraint.activate([
            pane.view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: SettingsLayout.margin),
            pane.view.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: Self.gap)
        ])
        fitWindow(animate: true)
    }

    private func contentHeight(_ pane: NSView) -> CGFloat {
        Self.gap + Self.headerHeight + previewGap.constant + previewHeight.constant + Self.gap
            + pane.fittingSize.height + SettingsLayout.margin
    }

    /// Sizes the window to its pane, keeping the title bar where it is unless the window would leave the screen.
    private func fitWindow(animate: Bool = false) {
        guard let shownPane else { return }
        let change = (contentHeight(shownPane) - window.contentLayoutRect.height).rounded()
        guard change != 0 else { return }
        var frame = window.frame
        frame.size.height += change
        frame.origin.y -= change
        if let visible = window.screen?.visibleFrame {
            frame.origin.y = max(frame.origin.y, min(visible.minY, visible.maxY - frame.height))
        }
        window.setFrame(frame, display: true, animate: animate && window.isVisible
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// What the menu bar says the camera is doing.
    func showStatus(_ title: String, tone: NSColor) {
        guard statusTitle.stringValue != title || statusDot.contentTintColor != tone else { return }
        statusTitle.stringValue = title
        statusTitle.toolTip = title
        statusDot.contentTintColor = tone
    }

    private func refreshUpdates() {
        checkUpdates.isEnabled = updater.canCheck
        automaticUpdates.isEnabled = updater.unavailableReason == nil
        automaticUpdates.state = updater.automaticChecks ? .on : .off
        updateDetail.stringValue = updater.unavailableReason ?? "Checks daily when enabled. You choose when to install. Close the preview and stop using the camera before updating. Settings and downloaded ADB are retained."
    }

    @objc private func toggleAutomaticUpdates() { updater.setAutomaticChecks(automaticUpdates.state == .on) }
    @objc private func openReleases() { NSWorkspace.shared.open(URL(string: "https://github.com/Bigsy/droid-doze-cam/releases")!) }
    @objc private func togglePreview() { setPreview(showPreview.state == .on) }

    /// The picture is as wide as the cards when the screen has room beside the tallest pane, and smaller
    /// on a short screen, so it stays the same size when the pane changes.
    func layOutPreview(_ shown: Bool) {
        showPreview.state = shown ? .on : .off
        preview.isHidden = !shown
        previewHeight.constant = 0
        previewGap.constant = shown ? 12 : 0
        if shown {
            let room = window.screen?.visibleFrame.height ?? .greatestFiniteMagnitude
            let chrome = window.frame.height - window.contentLayoutRect.height
            let tallest = panes.map { contentHeight($0.view) }.max() ?? 0
            previewHeight.constant = max(160, min(SettingsLayout.width * 9 / 16, room - chrome - tallest)).rounded()
        }
        fitWindow()
    }

    private func setPreview(_ shown: Bool) {
        layOutPreview(shown)
        if shown { preview.start() } else { preview.stop() }
    }

    /// The phone camera must not keep running behind a closed window, and Settings opens without it.
    func windowWillClose(_ notification: Notification) { setPreview(false) }

    func windowDidBecomeKey(_ notification: Notification) { refreshReadiness() }

    func show(setupTab: Bool = false) {
        loadControls()
        refreshReadiness()
        if setupTab { select("Setup") }
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        loadCameraCapabilities()
    }

    /// Shows a change made from the menu bar.
    func reload() { loadControls() }

    /// The phone zoom range for the camera saved for `serial`: the phone's own once its cameras have
    /// been read, else wide enough for the saved ratio.
    func phoneZoomRange(for serial: String?, saved: CameraCaptureSettings) -> ClosedRange<Double> {
        let cameras = serial != nil && serial == activeSerial ? availableCameras : []
        let info = cameras.first { camera in saved.cameraID.map { camera.id == $0 } ?? (camera.facing == saved.facing) }
        return Self.zoomRange(info, saved: saved.cameraZoom)
    }

    private static func zoomRange(_ info: AndroidCameraInfo?, saved: Double) -> ClosedRange<Double> {
        let lower = min(100, max(0.1, info?.minimumZoom ?? min(1, saved)))
        let upper = max(lower, min(100, info?.maximumZoom ?? max(4, saved)))
        return lower...upper
    }

    private func loadControls() {
        // The service reads the choices saved for the phone it uses, including while that phone is unplugged.
        // Show the phone in use, else stay on the plugged-in phone found earlier, else the preferred phone.
        let known = CameraSetup.knownPhones
        let serial = CameraSetup.phoneInUse(ServiceStatusFile(directory: supportDirectory).read())
            ?? activeSerial.flatMap { known.contains($0) ? $0 : nil } ?? known.first
        if let serial, serial != activeSerial { activeSerial = serial; availableCameras = []; availableEncoders = [] }
        let savedCapture = store.readCapture(for: activeSerial)
        refreshCameraChoices(cameras: availableCameras, saved: savedCapture)
        resolution.selectItem(withTag: sizes.firstIndex(of: savedCapture.size) ?? 2)
        frameRate.selectItem(withTag: savedCapture.fps)
        bitrate.selectItem(withTag: savedCapture.bitrate)
        selectCamera(savedCapture)
        refreshPhoneControls(savedCapture)
        updateFrameRateAvailability()
        let appearance = store.read()
        rotation.selectItem(withTag: appearance.rotation)
        fit.selectItem(withTag: appearance.fit == .fill ? 1 : 0)
        zoom.selectItem(withTag: zoom.itemArray.min(by: {
            abs(Double($0.tag) / 100 - appearance.zoom) < abs(Double($1.tag) / 100 - appearance.zoom)
        })?.tag ?? 100)
        mirror.state = appearance.mirror ? .on : .off
        backgroundBlur.state = appearance.backgroundBlur ? .on : .off
        blurStrength.integerValue = appearance.blurRadius
        blurStrength.isEnabled = appearance.backgroundBlur
        fitWindow()
    }

    /// Asking the phone for its cameras takes seconds, so it runs off the main thread. The phone is the
    /// one the service is using, else the set-up phone that is plugged in.
    private func loadCameraCapabilities() {
        cameraLoad &+= 1
        let load = cameraLoad
        capabilities.isHidden = false
        capabilities.stringValue = "Reading phone capabilities…"
        fitWindow()
        let inUse = CameraSetup.phoneInUse(ServiceStatusFile(directory: supportDirectory).read())
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                let tools = try AndroidTools(Configuration())
                let serial = try inUse ?? ADBDevice.select(tools.devices(), known: CameraSetup.knownPhones).serial
                return try tools.cameras(serial: serial)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.cameraLoad == load else { return }
                switch result {
                case .success(let listing):
                    self.activeSerial = listing.device.serial
                    self.availableCameras = listing.cameras
                    self.availableEncoders = listing.encoders
                    let saved = self.store.readCapture(for: self.activeSerial)
                    self.refreshCameraChoices(cameras: listing.cameras, saved: saved)
                    self.selectCamera(saved)
                    self.refreshPhoneControls(saved)
                    self.updateFrameRateAvailability()
                case .failure:
                    self.capabilities.isHidden = false
                    self.capabilities.stringValue = "Phone unavailable. Check Setup to reconnect."
                }
                self.fitWindow()
            }
        }
    }

    private func selectCamera(_ saved: CameraCaptureSettings) {
        facing.selectItem(withTag: cameraChoices.firstIndex(where: {
            $0.id == saved.cameraID && $0.facing == saved.facing
        }) ?? 0)
    }

    @objc private func refreshReadiness() {
        guard !setupBusy else { return }
        readinessCheck &+= 1
        let check = readinessCheck
        setupHeading.stringValue = "Checking setup…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = CameraSetup.readiness()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.readinessCheck == check else { return }
                self.showReadiness(report)
            }
        }
    }

    private func showSetupIcon(ready: Bool) {
        setupIcon.image = NSImage(systemSymbolName: ready ? "checkmark.seal.fill" : "wrench.and.screwdriver.fill", accessibilityDescription: nil)
        setupIcon.contentTintColor = ready ? .systemGreen : .controlAccentColor
    }

    func showReadiness(_ report: CameraReadiness) {
        setupHeading.stringValue = report.ready ? "Ready for calls" : "Finish setup"
        setupGuidance.stringValue = report.guidance
        showSetupIcon(ready: report.ready)
        extensionSettings.isHidden = !(report.extensionState == .approvalRequired ||
            (report.extensionState == .unavailable && report.items[3].ready))
        let reopen = preview.refreshCameraAvailability(systemCameraAvailable: report.extensionState == .available)
        reopenPreview.isHidden = !reopen
        setUp.isHidden = reopen || report.extensionState == .approvalRequired || report.extensionState == .restartRequired
        // The next step is the highlighted button; once everything is ready there is none.
        setUp.keyEquivalent = report.ready ? "" : "\r"
        extensionSettings.keyEquivalent = setUp.isHidden && !extensionSettings.isHidden ? "\r" : ""
        if reopen {
            setupHeading.stringValue = report.ready ? "Webcam ready · refresh preview" : "Finish setup"
            setupGuidance.stringValue = report.guidance + " Reopen this app to refresh its preview camera list. The camera service keeps running."
        }
        readiness.show(report.items.map { item in
            let icon = NSImageView(image: NSImage(systemSymbolName: item.ready ? "checkmark.circle.fill" : "circle", accessibilityDescription: item.ready ? "Ready" : "Needs attention")!)
            icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
            icon.contentTintColor = item.ready ? .systemGreen : .tertiaryLabelColor
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            let detail = NSTextField(wrappingLabelWithString: item.detail)
            detail.textColor = .secondaryLabelColor
            detail.alignment = .right
            detail.preferredMaxLayoutWidth = 360
            return SettingsRow(item.name, symbol: icon, detail)
        })
        fitWindow()
    }

    @objc private func openExtensionSettings() { setup.openExtensionSettings() }

    @objc private func reopenForPreview() {
        setPreview(false)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if let error {
                    let alert = NSAlert()
                    alert.messageText = "Could not reopen DroidDozeCam"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                } else { NSApplication.shared.terminate(nil) }
            }
        }
    }

    private func performSetup(_ message: String, operation: @escaping @MainActor (CameraSetup) async -> Void) {
        guard !setupBusy else { return }
        setupBusy = true
        readinessCheck &+= 1
        setupHeading.stringValue = message
        setupActions.forEach { $0.isEnabled = false }
        Task {
            await operation(setup)
            setupBusy = false
            setupActions.forEach { $0.isEnabled = true }
            refreshReadiness()
        }
    }

    @objc private func setUpCamera() {
        performSetup("Checking the phone and setting up the camera…") { await $0.begin() }
    }

    @objc private func restartCameraService() {
        performSetup("Restarting the camera service…") { await $0.restartService() }
    }

    @objc private func downloadADB() {
        setup.downloadADB()
        refreshReadiness()
    }

    @objc private func chooseADB() {
        performSetup("Checking ADB…") { await $0.chooseADB() }
    }

    @objc private func removeCameraSetup() {
        performSetup("Removing camera setup…") { await $0.remove() }
    }

    private func populateCameraChoices() {
        facing.removeAllItems()
        for (index, choice) in cameraChoices.enumerated() {
            facing.addItem(withTitle: choice.title)
            facing.lastItem?.tag = index
        }
    }

    private func refreshCameraChoices(cameras: [AndroidCameraInfo], saved: CameraCaptureSettings) {
        cameraChoices = Array(cameraChoices.prefix(3))
        for camera in cameras {
            cameraChoices.append(CameraChoice(title: "\(camera.facing.capitalized) camera (ID \(camera.id))", facing: camera.facing, id: camera.id))
        }
        if let id = saved.cameraID, !cameraChoices.contains(where: { $0.id == id }) {
            cameraChoices.append(CameraChoice(title: "Saved camera (ID \(id))", facing: saved.facing, id: id))
        }
        populateCameraChoices()
    }

    private func cameraInfo() -> AndroidCameraInfo? {
        let choice = cameraChoices[facing.selectedItem?.tag ?? 0]
        return availableCameras.first { camera in
            if let id = choice.id { return camera.id == id }
            return camera.facing == choice.facing
        }
    }

    private func refreshTuning(_ saved: CameraCaptureSettings, info: AndroidCameraInfo?) {
        for menu in [exposure, focus, balance] {
            menu.removeAllItems()
            menu.addItem(withTitle: "Automatic")
            menu.lastItem?.tag = 0
        }
        let tuning = saved.tuning
        if let info, let step = info.exposureStepEV {
            for value in info.exposureSteps where value != 0 {
                exposure.addItem(withTitle: String(format: "%+.2f EV", Double(value) * step))
                exposure.lastItem?.tag = value
            }
        }
        if let limit = info?.maximumFocus {
            let positions = [0.0, 0.25, 0.5, 1, 1.5, 2, 2.5, 3, 4, 5, 7.5, 10, 15, 20].filter { $0 < limit } + [limit]
            for position in positions {
                focus.addItem(withTitle: position == 0 ? "Infinity" : String(format: "%.2f D", position))
                focus.lastItem?.representedObject = position
            }
        }
        let names = [2: "Incandescent", 3: "Fluorescent", 4: "Warm fluorescent", 5: "Daylight",
                     6: "Cloudy daylight", 7: "Twilight", 8: "Shade"]
        for mode in info?.whiteBalanceModes ?? [] {
            guard let title = names[mode] else { continue }
            balance.addItem(withTitle: title)
            balance.lastItem?.tag = mode
        }
        // Keep saved values during a capability refresh or while the phone is disconnected.
        for (menu, tag) in [(exposure, tuning.exposureSteps), (balance, tuning.whiteBalance)] {
            if !menu.selectItem(withTag: tag) {
                menu.addItem(withTitle: "Saved (\(tag))")
                menu.lastItem?.tag = tag
                menu.select(menu.lastItem)
            }
        }
        if let distance = tuning.focus {
            if let item = focus.itemArray.first(where: { $0.representedObject as? Double == distance }) {
                focus.select(item)
            } else {
                focus.addItem(withTitle: String(format: "Saved (%.2f D)", distance))
                focus.lastItem?.representedObject = distance
                focus.select(focus.lastItem)
            }
        }
        for menu in [exposure, focus, balance] { menu.isEnabled = activeSerial != nil && menu.numberOfItems > 1 }
        lensDetail.stringValue = info.map { "\($0.facing.capitalized) camera · ID \($0.id). Choose a different camera in Capture." }
            ?? "Connect a phone to read supported camera controls."
    }

    @objc private func resetTuning() {
        guard activeSerial != nil else { return }
        for menu in [exposure, focus, balance] { menu.selectItem(at: 0) }
        saveCapture()
    }

    private func refreshPhoneControls(_ saved: CameraCaptureSettings) {
        let info = cameraInfo()
        refreshTuning(saved, info: info)
        sourceSizes = [nil]
        for mode in info?.modes ?? [] where !sourceSizes.contains(mode.size) { sourceSizes.append(mode.size) }
        if let savedSize = saved.cameraSize, !sourceSizes.contains(savedSize) { sourceSizes.append(savedSize) }
        cameraSize.removeAllItems()
        for (index, size) in sourceSizes.enumerated() {
            cameraSize.addItem(withTitle: size?.description ?? "Automatic (match output)")
            cameraSize.lastItem?.tag = index
        }
        cameraSize.selectItem(withTag: sourceSizes.firstIndex(of: saved.cameraSize) ?? 0)
        encoder.removeAllItems(); encoder.addItem(withTitle: "Automatic")
        for item in availableEncoders {
            encoder.addItem(withTitle: item.name + (item.hardware ? " (hardware)" : ""))
            encoder.lastItem?.representedObject = item.name
        }
        if let name = saved.videoEncoder {
            if let item = encoder.itemArray.first(where: { $0.representedObject as? String == name }) { encoder.select(item) }
            else { encoder.addItem(withTitle: name + " (saved)"); encoder.lastItem?.representedObject = name; encoder.select(encoder.lastItem) }
        }
        let range = Self.zoomRange(info, saved: saved.cameraZoom)
        cameraZoom.configure(minimum: range.lowerBound, maximum: range.upperBound, selected: saved.cameraZoom)
        torch.state = saved.cameraTorch ? .on : .off
        for control: NSControl in [cameraSize, encoder, cameraZoom, torch] { control.isEnabled = activeSerial != nil }
        capabilities.isHidden = info != nil
        capabilities.stringValue = "Connect your phone to load camera options."
    }

    private func updateFrameRateAvailability() {
        let output = sizes[resolution.selectedItem?.tag ?? 2]
        let selectedSource = sourceSizes[cameraSize.selectedItem?.tag ?? 0]
        let info = cameraInfo()
        frameRate.autoenablesItems = false
        for item in frameRate.itemArray {
            item.isEnabled = !(output == .ultraHD && item.tag > 60)
            let source = selectedSource ?? (item.tag > 60 ? output : nil)
            let reported = info?.reports(size: source, fps: item.tag)
            item.title = "\(item.tag) fps" + (reported == false ? " (not reported)" : item.tag > 60 ? " (high speed)" : "")
        }
        if output == .ultraHD && frameRate.selectedItem?.tag == 120 { frameRate.selectItem(withTag: 60) }
    }

    @objc private func saveCapture() {
        let camera = cameraChoices[facing.selectedItem?.tag ?? 0]
        let old = store.readCapture(for: activeSerial)
        if old.cameraID != camera.id || old.facing != camera.facing {
            // Source size, zoom and torch belong to this camera; don't carry them to a different lens.
            refreshPhoneControls(CameraCaptureSettings(size: old.size, fps: old.fps, bitrate: old.bitrate,
                facing: camera.facing, cameraID: camera.id, videoEncoder: old.videoEncoder))
        }
        updateFrameRateAvailability()
        let selected = CameraCaptureSettings(size: sizes[resolution.selectedItem?.tag ?? 2],
            fps: frameRate.selectedItem?.tag ?? 60,
            bitrate: bitrate.selectedItem?.tag ?? 20_000_000,
            facing: camera.facing, cameraID: camera.id,
            cameraSize: sourceSizes[cameraSize.selectedItem?.tag ?? 0],
            cameraZoom: cameraZoom.zoom, cameraTorch: torch.state == .on,
            videoEncoder: encoder.selectedItem?.representedObject as? String,
            tuning: CameraTuning(exposureSteps: exposure.selectedItem?.tag ?? 0,
                                 focus: focus.selectedItem?.representedObject as? Double,
                                 whiteBalance: balance.selectedItem?.tag ?? 0))
        store.writeCapture(selected, for: activeSerial)
    }

    @objc private func saveAppearance() {
        blurStrength.isEnabled = backgroundBlur.state == .on
        store.write(CameraTransform(rotation: rotation.selectedItem?.tag ?? 0,
                                    mirror: mirror.state == .on,
                                    fit: fit.selectedItem?.tag == 1 ? .fill : .fit,
                                    zoom: Double(zoom.selectedItem?.tag ?? 100) / 100,
                                    backgroundBlur: backgroundBlur.state == .on,
                                    blurRadius: blurStrength.integerValue))
    }
}
