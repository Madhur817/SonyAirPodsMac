//
//  DiskImageInstallTests.swift
//  OpenSoundLinkTests
//
//  The updater's real disk image path (UpdatePackage.swift) against a real
//  disk image: mount read-only and hidden, copy the app out with ditto,
//  check its bundle ID, version and code signature, detach.
//
//  The full test runs only when OSL_TEST_DMG names a disk image, as in CI
//  right after packaging/dmg/make_dmg.sh builds one:
//
//    OSL_TEST_DMG=OpenSoundLink.dmg OSL_TEST_BUNDLE_ID=<id> OSL_TEST_VERSION=<x.y.z> \
//      swift test --filter DiskImageInstallTests
//
//  Elsewhere (Linux, a plain `swift test`) it is skipped.
//

import XCTest
#if canImport(UpdateCore)
@testable import UpdateCore
#else
@testable import OpenSoundLink
#endif

final class DiskImageInstallTests: XCTestCase {

    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiskImageInstallTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch = scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    func testInstallsFromTheBuiltDiskImage() throws {
        guard let path = environment["OSL_TEST_DMG"], !path.isEmpty else {
            throw XCTSkip("Set OSL_TEST_DMG to a disk image built by packaging/dmg/make_dmg.sh to run this test")
        }
        let appName = environment["OSL_TEST_APP_NAME"] ?? "OpenSoundLink"
        let bundleID = try XCTUnwrap(environment["OSL_TEST_BUNDLE_ID"], "OSL_TEST_BUNDLE_ID must name the app's bundle ID")
        let version = try XCTUnwrap(environment["OSL_TEST_VERSION"], "OSL_TEST_VERSION must name the app's version")

        // A copy under a unique name, so `hdiutil info` shows whether it's still attached.
        let source = URL(fileURLWithPath: path)
        let diskImage = scratch.appendingPathComponent("Update-\(UUID().uuidString).dmg")
        try FileManager.default.copyItem(at: source, to: diskImage)
        let work = scratch.appendingPathComponent("Work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        var logged: [String] = []
        let app = try UpdatePackage.extractApp(fromDiskImage: diskImage, appName: appName,
                                               into: work.appendingPathComponent("Extracted", isDirectory: true),
                                               mountParent: work) { logged.append($0) }
        print("DiskImageInstallTests: extracted \(app.path)")

        // The copy is a real app outside the image…
        XCTAssertEqual(app.lastPathComponent, "\(appName).app")
        XCTAssertTrue(app.path.hasPrefix(work.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/\(appName)").path))
        // …that passes the updater's checks.
        let info = try UpdatePackage.infoDictionary(ofAppAt: app)
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, bundleID)
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, version)
        XCTAssertEqual(try UpdateCheck.validateDownloadedApp(info: info, bundleIdentifier: bundleID, currentVersion: "0.0.1"),
                       SemanticVersion(version))
        XCTAssertThrowsError(try UpdateCheck.validateDownloadedApp(info: info, bundleIdentifier: bundleID,
                                                                   currentVersion: version))
        XCTAssertNil(UpdatePackage.codeSignatureProblem(of: app))

        // Nothing is left mounted, and the mount folder is gone.
        XCTAssertEqual(logged, [], "detach needed -force or failed")
        try assertNotAttached(diskImage)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: work.path)
        XCTAssertEqual(leftovers, ["Extracted"], "the mount point should be removed")

        // A tampered copy fails the signature check (Info.plist is sealed by it).
        let infoPlist = app.appendingPathComponent("Contents/Info.plist")
        let handle = try FileHandle(forWritingTo: infoPlist)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        XCTAssertNotNil(UpdatePackage.codeSignatureProblem(of: app))
        print("DiskImageInstallTests: mounted, copied, verified and detached \(source.lastPathComponent) (\(bundleID) \(version))")
    }

    func testAnImageThatWontMountLeavesNothingBehind() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil") else {
            throw XCTSkip("hdiutil exists only on macOS")
        }
        let bogus = scratch.appendingPathComponent("Bogus-\(UUID().uuidString).dmg")
        try Data(repeating: 0x42, count: 4096).write(to: bogus)
        let work = scratch.appendingPathComponent("Work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        XCTAssertThrowsError(try UpdatePackage.extractApp(fromDiskImage: bogus, appName: "OpenSoundLink",
                                                          into: work.appendingPathComponent("Extracted"),
                                                          mountParent: work)) { error in
            guard case UpdateInstallError.diskImageFailed = error else {
                return XCTFail("expected diskImageFailed, got \(error)")
            }
        }
        try assertNotAttached(bogus)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: work.path).contains { $0.hasPrefix("Mount-") })
    }

    func testProcessTimeoutStopsAStuckTool() throws {
        guard FileManager.default.isExecutableFile(atPath: "/bin/sleep") else { throw XCTSkip("no /bin/sleep") }
        let start = Date()
        let result = try UpdatePackage.run("/bin/sleep", ["30"], timeout: 1)
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 15)
    }

    private func assertNotAttached(_ diskImage: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let info = try UpdatePackage.run("/usr/bin/hdiutil", ["info"], timeout: 60)
        XCTAssertEqual(info.status, 0, info.output, file: file, line: line)
        XCTAssertFalse(info.output.contains(diskImage.lastPathComponent),
                       "\(diskImage.lastPathComponent) is still attached:\n\(info.output)", file: file, line: line)
    }
}
