//
//  AppDelegate.swift
//  OpenSoundLink
//
//  Owns the menu bar item, the popover, the floating HUD panel and wires the
//  Bluetooth manager, audio-routing monitor and global hotkey together.
//

import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private let state = HeadsetState()
    private let updater = UpdateController()
    /// Lazy: loaded after migrateLegacySettings() has copied older builds' settings.
    private lazy var scenes = SceneStore()
    private lazy var bluetooth = HeadsetController(state: state)
    private lazy var audioMonitor = AudioRoutingMonitor(state: state)
    private lazy var hud = ConnectionHUDController(state: state)
    private lazy var automation = AutomationController(state: state, manager: bluetooth, scenes: scenes)
    private lazy var mainWindow = MainWindowController(state: state, manager: bluetooth, updater: updater,
                                                       scenes: scenes, automation: automation)
    private var hotkey: HotkeyManager?
    private var sceneHotkey: HotkeyManager?

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var popoverEventMonitor: Any?
    private var cancellables = Set<AnyCancellable>()
    /// Set when this copy moved itself to Applications and is quitting before it started anything.
    private var quittingAfterMove = false

    // MARK: NSApplicationDelegate

    func applicationWillFinishLaunching(_ notification: Notification) {
        migrateLegacySettings()
        // The URL scheme (opensoundlink://…), also when a URL launches the app.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar app: no Dock icon unless the main window is open.
        NSApp.setActivationPolicy(.accessory)
        // Opened from Downloads or the disk image: offer to move to
        // Applications first. If the user agrees, this copy quits and the
        // moved one launches (and asks any other running copy to quit).
        if ApplicationMover.offerMoveIfNeeded() {
            quittingAfterMove = true
            NSApp.terminate(nil)
            return
        }
        UserDefaults.standard.register(defaults: [AppSettings.hideMenuBarIconWhenDisconnected: true])

        setUpStatusItem()
        setUpPopover()
        observeState()

        automation.start()
        bluetooth.onDeviceReady = { [weak self] in
            // Connect rules first; they show no HUD of their own.
            self?.automation.headsetReady()
            guard let self = self, !self.popover.isShown else { return }
            // The window already shows it.
            if self.mainWindow.isVisible && NSApp.isActive { return }
            self.hud.show(reason: .connected)
        }
        // Two copies would fight over the headset's single control channel
        // (e.g. an old build still running after downloading a new one).
        if quitOtherInstances() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.startBluetooth() }
        } else {
            startBluetooth()
        }

        hotkey = HotkeyManager(keyCode: UInt32(kVK_ANSI_A),
                               modifiers: UInt32(optionKey | cmdKey)) { [weak self] in
            self?.cycleSoundMode()
        }
        if hotkey?.register() == false {
            NSLog("[%@] ⌥⌘A is already taken by another app", AppInfo.name)
        }
        sceneHotkey = HotkeyManager(keyCode: UInt32(kVK_ANSI_S),
                                    modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak self] in
            self?.cycleScene()
        }
        if sceneHotkey?.register() == false {
            NSLog("[%@] ⌃⌥⌘S is already taken by another app", AppInfo.name)
        }

        // The first automatic check runs about 15 s after launch, then daily.
        updater.start()

        // First launch: show the window once, so the app is easy to find even
        // when the menu bar icon is hidden (no headphones connected yet).
        if !UserDefaults.standard.bool(forKey: AppSettings.hasShownWelcome) {
            UserDefaults.standard.set(true, forKey: AppSettings.hasShownWelcome)
            mainWindow.show()
        }
    }

    func showMainWindow(section: MainSection? = nil) {
        closePopover()
        mainWindow.show(section: section)
    }

    /// "Check for Updates…" in the app menu: shows Settings, where the result
    /// appears, and checks now.
    func checkForUpdates() {
        showMainWindow(section: .settings)
        updater.checkForUpdates(userInitiated: true)
    }

    /// Opening the app again (Finder, Spotlight, Dock) shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return false
    }

    /// Closing the window doesn't quit: the menu bar item keeps running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func startBluetooth() {
        bluetooth.start()
        audioMonitor.start()
    }

    /// Asks other running copies of this app to quit, including builds from
    /// before the rename. Returns true if any were found.
    private func quitOtherInstances() -> Bool {
        let bundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 } + AppInfo.legacyBundleIdentifiers
        let others = bundleIDs
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .filter { $0 != NSRunningApplication.current }
        for app in others {
            DiagnosticLog.shared.log("quitting another running copy: \(app.bundleIdentifier ?? "?") (pid \(app.processIdentifier))")
            app.terminate()
        }
        return !others.isEmpty
    }

    /// Earlier builds kept their settings under other bundle identifiers. Copy
    /// them over once, without replacing anything already set; where two earlier
    /// builds disagree, the newer one (first in the list) wins.
    private func migrateLegacySettings() {
        let defaults = UserDefaults.standard
        guard let bundleID = Bundle.main.bundleIdentifier,
              !defaults.bool(forKey: AppSettings.migratedLegacySettings) else { return }
        var alreadySet = Set((defaults.persistentDomain(forName: bundleID) ?? [:]).keys)
        for legacyID in AppInfo.legacyBundleIdentifiers {
            guard let old = defaults.persistentDomain(forName: legacyID) else { continue }
            for (key, value) in old where !alreadySet.contains(key) {
                defaults.set(value, forKey: key)
                alreadySet.insert(key)
            }
        }
        defaults.set(true, forKey: AppSettings.migratedLegacySettings)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if quittingAfterMove { return }
        hotkey?.unregister()
        sceneHotkey?.unregister()
        audioMonitor.stop()
        bluetooth.stop()
    }

    // MARK: Status item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        updateStatusItem()
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let symbol = state.deviceForm.symbolName
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: AppInfo.name)
            ?? NSImage(systemSymbolName: "headphones", accessibilityDescription: AppInfo.name)
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = !state.isDeviceConnected

        var tooltip = state.isDeviceConnected ? state.deviceName : "No headphones connected"
        if state.isDeviceConnected {
            if state.isSony {
                tooltip += " — \(state.soundMode.displayName)"
            } else if let mode = state.noiseModeDisplay {
                tooltip += " — \(mode.title)"
            }
            if let battery = state.primaryBattery { tooltip += " — \(battery.level)%" }
        }
        button.toolTip = tooltip

        // Optionally hide the icon while no headphones are connected.
        let hide = UserDefaults.standard.bool(forKey: AppSettings.hideMenuBarIconWhenDisconnected)
        let visible = state.isDeviceConnected || !hide || popover.isShown
        if statusItem?.isVisible != visible { statusItem?.isVisible = visible }
    }

    private func observeState() {
        // Any published change can affect the icon or tooltip; coalesce to one
        // update per run-loop turn.
        state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)
        // The "show only when connected" setting.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)
    }

    // MARK: Popover

    private func setUpPopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(state: state, manager: bluetooth, updater: updater, scenes: scenes,
                                         onOpenMainWindow: { [weak self] in self?.showMainWindow() },
                                         onOpenUpdates: { [weak self] in self?.showMainWindow(section: .settings) })
        )
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        // Headsets close the control channel when idle; reopen it and refresh
        // battery/mode every time the user looks.
        bluetooth.ensureControlChannel()
        bluetooth.refreshStatus()

        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()

        popoverEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in self?.closePopover()
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        if let monitor = popoverEventMonitor {
            NSEvent.removeMonitor(monitor)
            popoverEventMonitor = nil
        }
    }

    // MARK: Hotkey

    private func cycleSoundMode() {
        // Sony: Noise Cancelling → Ambient Sound → Off, as always. Other
        // brands: their modes in the driver's order (levels skipped).
        guard bluetooth.cycleNoiseControl() != nil else {
            NSSound.beep()
            return
        }
        hud.show(reason: .modeChanged)
    }

    /// ⌃⌥⌘S: the next saved scene.
    private func cycleScene() {
        guard let scene = automation.cycleScene() else {
            NSSound.beep()
            return
        }
        if !popover.isShown { hud.show(reason: .sceneApplied(scene.name)) }
    }

    // MARK: URL scheme

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: text) else { return }
        // A URL that launched the app arrives before the headset is attached.
        Task { @MainActor [weak self] in
            guard let self = self, !self.quittingAfterMove else { return }
            _ = await self.automation.waitForHeadset(timeout: 5)
            self.automation.handle(url: url)
        }
    }
}

// MARK: - Floating HUD panel

/// A borderless, non-activating panel that slides in at the top-right of the
/// active screen, like the AirPods connection banner, then fades out.
final class ConnectionHUDController {
    private let state: HeadsetState
    private var panel: NSPanel?
    private var hostingView: NSHostingView<ConnectionHUDView>?
    private var dismissWork: DispatchWorkItem?
    /// Bumped on every show so a stale fade-out never hides a fresh banner.
    private var generation = 0

    private let displayDuration: TimeInterval = 3.0
    private let animationDuration: TimeInterval = 0.35
    private let screenInset: CGFloat = 14
    private let slideDistance: CGFloat = 24

    init(state: HeadsetState) {
        self.state = state
    }

    func show(reason: HUDReason) {
        generation &+= 1
        let panel = makePanelIfNeeded()
        hostingView?.rootView = ConnectionHUDView(state: state, reason: reason)

        let target = targetFrame()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let alreadyVisible = panel.isVisible && panel.alphaValue > 0.01

        if !alreadyVisible {
            var start = target
            if !reduceMotion { start.origin.x += slideDistance }
            panel.setFrame(start, display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
        panel.invalidateShadow()

        // Restart the dismiss timer on every show (e.g. repeated hotkey presses).
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + displayDuration, execute: work)
    }

    func dismiss() {
        guard let panel = panel, panel.isVisible else { return }
        let generation = self.generation
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var end = panel.frame
        if !reduceMotion { end.origin.x += slideDistance }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(end, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Don't hide a panel that was re-shown while it was fading out.
            guard let self = self, self.generation == generation else { return }
            self.panel?.orderOut(nil)
        })
    }

    private func makePanelIfNeeded() -> NSPanel {
        if let panel = panel { return panel }

        let size = ConnectionHUDView.size
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false

        let hosting = NSHostingView(rootView: ConnectionHUDView(state: state, reason: .connected))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting
        return panel
    }

    /// Top-right corner of the screen the user is working on (the one under
    /// the mouse pointer), below the menu bar.
    private func targetFrame() -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = ConnectionHUDView.size
        return NSRect(x: visible.maxX - size.width - screenInset,
                      y: visible.maxY - size.height - screenInset,
                      width: size.width,
                      height: size.height)
    }
}
