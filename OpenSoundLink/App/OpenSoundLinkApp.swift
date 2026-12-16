//
//  OpenSoundLinkApp.swift
//  OpenSoundLink
//
//  Menu-bar app: the popover and main window are owned by AppDelegate.
//  LSUIElement = YES in Info.plist keeps it out of the Dock and app switcher.
//

import SwiftUI

@main
struct OpenSoundLinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // A scene is required; an empty Settings scene opens no window.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { appDelegate.checkForUpdates() }
            }
            // ⌘, opens the main window's Settings page instead of an empty window.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appDelegate.showMainWindow(section: .settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
