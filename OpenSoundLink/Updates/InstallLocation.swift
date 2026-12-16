//
//  InstallLocation.swift
//  OpenSoundLink
//
//  The pure logic behind "Move to Applications" on launch: whether the
//  running copy is installed, what to do about a copy already in
//  /Applications, and which mounted disk image (if any) the app was opened
//  from. ApplicationMover.swift shows the alert and does the file work.
//
//  Foundation only and no I/O, so it's built with UpdateCore and unit-tested
//  on Linux.
//

import Foundation

enum InstallLocation {

    /// What the app found at `/Applications/<its bundle name>`.
    enum ExistingCopy: Equatable {
        case none
        /// Values from that app's Info.plist (nil when missing or unreadable).
        case app(bundleIdentifier: String?, version: String?)
    }

    enum Plan: Equatable {
        /// Already installed, a development build, or the user said not to ask.
        case stay
        /// Offer to move this copy to /Applications, replacing an older or
        /// equal copy of the same app if there is one.
        case offerMove(replacingExisting: Bool)
        /// /Applications already has a newer copy of this app: offer to open it.
        case offerOpenExisting(version: SemanticVersion)
        /// The move can't be done; say why and let the user do it in Finder.
        case cannotMove(Obstacle)
    }

    enum Obstacle: Equatable {
        /// No permission to write to /Applications (or to replace the copy there).
        case notWritable
        /// Something with this app's name that isn't this app, or a copy whose
        /// version can't be read: never replaced automatically.
        case existingItemNotReplaceable
    }

    /// Decides what to offer for a copy launched from `originalPath` (the path
    /// before App Translocation, see `UpdateCheck.isTranslocated`).
    static func plan(originalPath: String,
                     homeDirectory: String,
                     askingSuppressed: Bool,
                     bundleIdentifier: String,
                     currentVersion: String,
                     existing: ExistingCopy,
                     canWriteDestination: Bool) -> Plan {
        if askingSuppressed
            || isInApplicationsFolder(originalPath, homeDirectory: homeDirectory)
            || isDevelopmentBuild(originalPath) {
            return .stay
        }
        switch existing {
        case .none:
            return canWriteDestination ? .offerMove(replacingExisting: false) : .cannotMove(.notWritable)
        case let .app(identifier, versionText):
            guard identifier == bundleIdentifier,
                  let theirs = versionText.flatMap(SemanticVersion.init),
                  let ours = SemanticVersion(currentVersion) else {
                return .cannotMove(.existingItemNotReplaceable)
            }
            if theirs > ours { return .offerOpenExisting(version: theirs) }
            return canWriteDestination ? .offerMove(replacingExisting: true) : .cannotMove(.notWritable)
        }
    }

    /// True for anything inside /Applications or ~/Applications (including
    /// subfolders such as /Applications/Utilities).
    static func isInApplicationsFolder(_ path: String, homeDirectory: String) -> Bool {
        let path = normalized(path)
        var folders = ["/Applications"]
        let home = normalized(homeDirectory)
        if !home.isEmpty && home != "/" { folders.append(home + "/Applications") }
        return folders.contains { path.hasPrefix($0 + "/") }
    }

    /// Xcode's build folders: a developer running the app isn't asked to move it.
    static func isDevelopmentBuild(_ path: String) -> Bool {
        path.contains("/DerivedData/") || path.contains("/Build/Products/")
    }

    /// The mount point of the disk image holding `path`, read from
    /// `hdiutil info -plist` output; nil when `path` isn't on a mounted image.
    static func diskImageMountPoint(containing path: String, hdiutilInfo: Data) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: hdiutilInfo, options: [], format: nil),
              let root = plist as? [String: Any],
              let images = root["images"] as? [[String: Any]] else { return nil }
        let path = normalized(path)
        for image in images {
            for entity in image["system-entities"] as? [[String: Any]] ?? [] {
                guard let mountPoint = (entity["mount-point"] as? String).map(normalized),
                      !mountPoint.isEmpty, mountPoint != "/" else { continue }
                if path.hasPrefix(mountPoint + "/") { return mountPoint }
            }
        }
        return nil
    }

    /// `path` without a trailing slash (except for "/" itself).
    private static func normalized(_ path: String) -> String {
        var path = path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
