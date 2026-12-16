//
//  MainWindowController.swift
//  OpenSoundLink
//
//  Owns the main window. The app is a menu-bar (accessory) app; while the
//  window is open it becomes a regular app so it shows in the Dock and
//  ⌘-Tab, and goes back to accessory when the window closes.
//

import AppKit
import SwiftUI

final class MainWindowController: NSObject, NSWindowDelegate {
    private let state: SonyHeadphoneState
    private let manager: SonyBluetoothManager
    private let updater: UpdateController
    private let scenes: SceneStore
    private let automation: AutomationController
    let router = MainWindowRouter()
    private var window: NSWindow?

    /// Renamed when the layout changed size, so the window opens at the new
    /// default size once instead of a frame saved for the old layout.
    private static let frameAutosaveName = "MainWindowSettingsLayout"

    init(state: SonyHeadphoneState, manager: SonyBluetoothManager, updater: UpdateController, scenes: SceneStore,
         automation: AutomationController) {
        self.state = state
        self.manager = manager
        self.updater = updater
        self.scenes = scenes
        self.automation = automation
        super.init()
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show(section: MainSection? = nil) {
        let window = self.window ?? makeWindow()
        if let section = section { router.selection = section }
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Fresh status every time the window comes up.
        manager.ensureControlChannel()
        manager.refreshStatus()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 620),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered,
                              defer: false)
        window.title = AppInfo.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty unified toolbar makes the title bar as tall as System
        // Settings' (MainWindowMetrics.titleBarHeight); each page draws its
        // title there.
        window.toolbar = NSToolbar(identifier: "MainWindowToolbar")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 700, height: 480)
        window.contentViewController = NSHostingController(
            rootView: MainWindowView(state: state, router: router, manager: manager, updater: updater,
                                     scenes: scenes)
                .environmentObject(automation)
        )
        window.setFrameAutosaveName(Self.frameAutosaveName)
        if !window.setFrameUsingName(Self.frameAutosaveName) { window.center() }
        window.delegate = self
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        // Back to a menu-bar-only app.
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }
}
