//
//  SonyAirPodsMacApp.swift
//  SonyAirPodsMac
//
//  Menu-bar-only app: all UI lives in AppDelegate's NSStatusItem/NSPopover.
//  LSUIElement = YES in Info.plist keeps it out of the Dock and app switcher.
//

import SwiftUI

@main
struct SonyAirPodsMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // A scene is required; an empty Settings scene opens no window.
        Settings {
            EmptyView()
        }
    }
}
