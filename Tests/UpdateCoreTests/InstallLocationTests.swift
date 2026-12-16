//
//  InstallLocationTests.swift
//  OpenSoundLinkTests
//
//  "Move to Applications" on launch (InstallLocation.swift): when to offer
//  the move, what to do about a copy already in /Applications, and finding
//  the disk image the app was opened from.
//

import XCTest
#if canImport(UpdateCore)
@testable import UpdateCore
#else
@testable import OpenSoundLink
#endif

final class InstallLocationTests: XCTestCase {

    private let home = "/Users/alex"
    private let bundleID = "io.github.madhurkalia.OpenSoundLink"

    private func plan(from path: String = "/Users/alex/Downloads/OpenSoundLink.app",
                      suppressed: Bool = false,
                      version: String = "1.2.0",
                      existing: InstallLocation.ExistingCopy = .none,
                      writable: Bool = true) -> InstallLocation.Plan {
        InstallLocation.plan(originalPath: path, homeDirectory: home, askingSuppressed: suppressed,
                             bundleIdentifier: bundleID, currentVersion: version,
                             existing: existing, canWriteDestination: writable)
    }

    func testRecognizesTheApplicationsFolders() {
        XCTAssertTrue(InstallLocation.isInApplicationsFolder("/Applications/OpenSoundLink.app", homeDirectory: home))
        XCTAssertTrue(InstallLocation.isInApplicationsFolder("/Applications/Utilities/OpenSoundLink.app/", homeDirectory: home))
        XCTAssertTrue(InstallLocation.isInApplicationsFolder("/Users/alex/Applications/OpenSoundLink.app", homeDirectory: home + "/"))
        XCTAssertFalse(InstallLocation.isInApplicationsFolder("/Users/alex/Downloads/OpenSoundLink.app", homeDirectory: home))
        XCTAssertFalse(InstallLocation.isInApplicationsFolder("/Volumes/OpenSoundLink/OpenSoundLink.app", homeDirectory: home))
        XCTAssertFalse(InstallLocation.isInApplicationsFolder("/ApplicationsOld/OpenSoundLink.app", homeDirectory: home))
        // A home of "/" mustn't make /Applications/… match twice or "/Applications" itself count.
        XCTAssertFalse(InstallLocation.isInApplicationsFolder("/Applications", homeDirectory: "/"))
    }

    func testStaysWhenInstalledSuppressedOrADevelopmentBuild() {
        XCTAssertEqual(plan(from: "/Applications/OpenSoundLink.app"), .stay)
        XCTAssertEqual(plan(from: "/Users/alex/Applications/OpenSoundLink.app"), .stay)
        XCTAssertEqual(plan(suppressed: true), .stay)
        XCTAssertEqual(plan(from: "/Users/alex/Library/Developer/Xcode/DerivedData/OpenSoundLink-abc/Build/Products/Debug/OpenSoundLink.app"), .stay)
        XCTAssertEqual(plan(from: "/Users/alex/src/OpenSoundLink/build/Build/Products/Release/OpenSoundLink.app"), .stay)
    }

    func testOffersTheMoveFromDownloadsOrADiskImage() {
        XCTAssertEqual(plan(), .offerMove(replacingExisting: false))
        XCTAssertEqual(plan(from: "/Volumes/OpenSoundLink 1.2.0/OpenSoundLink.app"), .offerMove(replacingExisting: false))
        XCTAssertEqual(plan(writable: false), .cannotMove(.notWritable))
    }

    func testReplacesOnlyAnOlderOrEqualCopyOfTheSameApp() {
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: bundleID, version: "1.1.0")), .offerMove(replacingExisting: true))
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: bundleID, version: "1.2.0")), .offerMove(replacingExisting: true))
        XCTAssertEqual(plan(version: "1.2.0", existing: .app(bundleIdentifier: bundleID, version: "1.2.0-beta.2")),
                       .offerMove(replacingExisting: true))
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: bundleID, version: "1.1.0"), writable: false),
                       .cannotMove(.notWritable))
    }

    func testOffersANewerCopyInstead() {
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: bundleID, version: "1.3.0")),
                       .offerOpenExisting(version: SemanticVersion(major: 1, minor: 3)))
        // Even when this copy couldn't be moved there.
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: bundleID, version: "1.3.0"), writable: false),
                       .offerOpenExisting(version: SemanticVersion(major: 1, minor: 3)))
    }

    func testNeverReplacesAnotherAppOrAnUnreadableCopy() {
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: "com.example.Other", version: "1.0.0")),
                       .cannotMove(.existingItemNotReplaceable))
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: nil, version: nil)), .cannotMove(.existingItemNotReplaceable))
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: bundleID, version: nil)), .cannotMove(.existingItemNotReplaceable))
        XCTAssertEqual(plan(existing: .app(bundleIdentifier: bundleID, version: "latest")), .cannotMove(.existingItemNotReplaceable))
        XCTAssertEqual(plan(version: "dev", existing: .app(bundleIdentifier: bundleID, version: "1.0.0")),
                       .cannotMove(.existingItemNotReplaceable))
    }

    // MARK: Disk images

    private func hdiutilInfo(mountPoints: [String]) -> Data {
        let images: [[String: Any]] = [
            ["image-path": "/Users/alex/Downloads/Other.dmg",
             "system-entities": [["dev-entry": "/dev/disk4"], ["dev-entry": "/dev/disk4s1", "mount-point": "/Volumes/Other"]]],
            ["image-path": "/Users/alex/Downloads/OpenSoundLink-1.2.0.dmg",
             "system-entities": mountPoints.map { ["dev-entry": "/dev/disk5s1", "mount-point": $0] }],
        ]
        let plist: [String: Any] = ["framework": "1.0", "images": images]
        return try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    func testFindsTheDiskImageTheAppWasOpenedFrom() {
        let info = hdiutilInfo(mountPoints: ["/Volumes/OpenSoundLink"])
        XCTAssertEqual(InstallLocation.diskImageMountPoint(containing: "/Volumes/OpenSoundLink/OpenSoundLink.app", hdiutilInfo: info),
                       "/Volumes/OpenSoundLink")
        XCTAssertNil(InstallLocation.diskImageMountPoint(containing: "/Volumes/OpenSoundLink 2/OpenSoundLink.app", hdiutilInfo: info))
        XCTAssertNil(InstallLocation.diskImageMountPoint(containing: "/Users/alex/Downloads/OpenSoundLink.app", hdiutilInfo: info))
        XCTAssertNil(InstallLocation.diskImageMountPoint(containing: "/Volumes/OpenSoundLink.app", hdiutilInfo: info))
    }

    func testIgnoresUnreadableHdiutilOutput() {
        XCTAssertNil(InstallLocation.diskImageMountPoint(containing: "/Volumes/X/OpenSoundLink.app", hdiutilInfo: Data()))
        XCTAssertNil(InstallLocation.diskImageMountPoint(containing: "/Volumes/X/OpenSoundLink.app", hdiutilInfo: Data("nope".utf8)))
        // An image mounted at "/" (never real) mustn't match everything.
        XCTAssertNil(InstallLocation.diskImageMountPoint(containing: "/Users/alex/OpenSoundLink.app",
                                                         hdiutilInfo: hdiutilInfo(mountPoints: ["/"])))
    }
}
