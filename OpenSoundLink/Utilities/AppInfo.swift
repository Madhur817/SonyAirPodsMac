//
//  AppInfo.swift
//  OpenSoundLink
//
//  The app's name as the bundle reports it. The product name is set once, in
//  project.yml; window titles, the About page and diagnostics read it here.
//

import Foundation

enum AppInfo {
    static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "OpenSoundLink"
    }

    /// Bundle identifiers of earlier builds, newest first: before the move to the
    /// MadhurKalia account, and before the rename. Their running copies are asked
    /// to quit and their settings are copied over once.
    static let legacyBundleIdentifiers = [
        "io.github.madhur817.OpenSoundLink",
        "com.example.SonyAirPodsMac",
    ]
}
