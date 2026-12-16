//
//  UpdatePackage.swift
//  OpenSoundLink
//
//  The file and process work of installing an update, apart from the
//  networking: getting the app out of a downloaded disk image (mounted
//  read-only and hidden, copied out with ditto, always detached) or zip
//  (ditto -x -k), reading its Info.plist and checking its code signature.
//
//  Foundation and Security only, so it's also built in the SwiftPM target
//  UpdateCore, where an integration test runs it against the disk image CI
//  builds (`OSL_TEST_DMG`). Everything here blocks: call it off the main
//  thread. The tools it runs (hdiutil, ditto) exist only on macOS.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(Security)
import Security
#endif

enum UpdatePackage {

    /// How long hdiutil may take to attach or detach before it's stopped.
    static let hdiutilTimeout: TimeInterval = 60
    /// How long ditto may take to copy or unzip the app.
    static let copyTimeout: TimeInterval = 5 * 60

    // MARK: Disk image

    /// Mounts `diskImage` read-only and hidden at a new folder inside
    /// `mountParent`, copies its app into `directory` with ditto and detaches
    /// it again, whatever happened. Returns the copied app: `<appName>.app`,
    /// else the image's only app.
    static func extractApp(fromDiskImage diskImage: URL, appName: String, into directory: URL,
                           mountParent: URL, log: (String) -> Void = { _ in }) throws -> URL {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let mountPoint = mountParent.appendingPathComponent("Mount-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        do {
            try attach(diskImage, at: mountPoint)
        } catch {
            try? fileManager.removeItem(at: mountPoint)
            throw error
        }
        defer {
            detach(mountPoint, log: log)
            // Only removes the folder once nothing is mounted on it.
            try? fileManager.removeItem(at: mountPoint)
        }

        guard let source = try findApp(in: mountPoint, appName: appName) else {
            throw UpdateInstallError.appNotFound
        }
        let destination = directory.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        let copy = try run("/usr/bin/ditto", [source.path, destination.path], timeout: copyTimeout)
        guard copy.status == 0, !copy.timedOut else {
            throw UpdateInstallError.extractionFailed(copy.timedOut ? "ditto timed out" : copy.output)
        }
        removeQuarantine(from: destination)
        return destination
    }

    /// `hdiutil attach -nobrowse -readonly -noautoopen -mountpoint`: hidden
    /// from Finder, nothing opened. "Y" goes to stdin in case an image ever
    /// carries a licence agreement. On failure nothing stays attached.
    static func attach(_ diskImage: URL, at mountPoint: URL) throws {
        let result = try run("/usr/bin/hdiutil",
                             ["attach", "-nobrowse", "-readonly", "-noautoopen",
                              "-mountpoint", mountPoint.path, diskImage.path],
                             input: Data("Y\n".utf8), timeout: hdiutilTimeout)
        if result.timedOut || result.status != 0 {
            // A timed-out attach may still have mounted the image.
            if isMounted(mountPoint) { detach(mountPoint) }
            throw UpdateInstallError.diskImageFailed(result.timedOut ? "hdiutil timed out" : result.output)
        }
        guard isMounted(mountPoint) else {
            throw UpdateInstallError.diskImageFailed("hdiutil didn't mount it")
        }
    }

    /// `hdiutil detach`, then `-force` if that didn't work. Returns whether
    /// the mount point is free afterwards.
    @discardableResult
    static func detach(_ mountPoint: URL, log: (String) -> Void = { _ in }) -> Bool {
        for arguments in [["detach", mountPoint.path], ["detach", "-force", mountPoint.path]] {
            if let result = try? run("/usr/bin/hdiutil", arguments, timeout: hdiutilTimeout),
               result.status == 0, !result.timedOut {
                return true
            } else if !isMounted(mountPoint) {
                return true
            }
            log("hdiutil \(arguments.joined(separator: " ")) failed")
        }
        return !isMounted(mountPoint)
    }

    /// Something is mounted at `url`: its device differs from its parent's.
    static func isMounted(_ url: URL) -> Bool {
        let fileManager = FileManager.default
        guard let own = try? fileManager.attributesOfItem(atPath: url.path)[.systemNumber] as? NSNumber,
              let parent = try? fileManager.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.systemNumber]
                as? NSNumber else { return false }
        return own != parent
    }

    // MARK: Zip

    /// Unzips with `ditto -x -k` and returns the app inside: `<appName>.app`,
    /// else the archive's only app (e.g. one that has since been renamed).
    static func extractApp(fromZip archive: URL, appName: String, into directory: URL) throws -> URL {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let result = try run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path], timeout: copyTimeout)
        guard result.status == 0, !result.timedOut else {
            throw UpdateInstallError.extractionFailed(result.timedOut ? "ditto timed out" : result.output)
        }
        guard let app = try findApp(in: directory, appName: appName) else {
            throw UpdateInstallError.appNotFound
        }
        removeQuarantine(from: app)
        return app
    }

    // MARK: Checking the app

    static func infoDictionary(ofAppAt app: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw UpdateInstallError.appNotFound
        }
        return info
    }

    /// Why the app's code signature isn't intact, or nil if it is: every
    /// architecture, nested code and resources, strictly (what
    /// `codesign --verify --deep --strict` checks). A broken signature would
    /// stop the new copy from launching at all.
    static func codeSignatureProblem(of app: URL) -> String? {
        #if canImport(Security)
        var staticCode: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &staticCode)
        guard created == errSecSuccess, let code = staticCode else {
            return "Couldn't read the signature (OSStatus \(created))"
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, nil, &error)
        guard status == errSecSuccess else {
            let detail = error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String }
            return detail ?? "OSStatus \(status)"
        }
        return nil
        #else
        return "Code signatures can't be checked on this platform"
        #endif
    }

    // MARK: Private

    struct ProcessResult {
        let status: Int32
        let output: String
        let timedOut: Bool
    }

    /// Runs a tool, collecting stdout and stderr. Past `timeout` it's sent
    /// SIGTERM, then SIGKILL, and the result says it timed out.
    static func run(_ executable: String, _ arguments: [String], input: Data? = nil,
                    timeout: TimeInterval) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        let inputPipe = input.map { _ in Pipe() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        if let pipe = inputPipe, let input = input {
            // A tool that never reads stdin mustn't block us: write in the background.
            DispatchQueue.global(qos: .utility).async {
                try? pipe.fileHandleForWriting.write(contentsOf: input)
                try? pipe.fileHandleForWriting.close()
            }
        }
        // Read concurrently so a chatty tool can't fill the pipe and stall.
        let reader = DispatchGroup()
        let collected = OutputBox()
        reader.enter()
        DispatchQueue.global(qos: .utility).async {
            collected.data = outputPipe.fileHandleForReading.readDataToEndOfFile()
            reader.leave()
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 5) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 5)
            }
        }
        // A grandchild holding the pipe open mustn't hang us either.
        _ = reader.wait(timeout: .now() + 5)
        let output = String(decoding: collected.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let status = process.isRunning ? -1 : process.terminationStatus
        return ProcessResult(status: status, output: output, timedOut: timedOut)
    }

    private final class OutputBox: @unchecked Sendable {
        var data = Data()
    }

    /// `<appName>.app` in `folder`, else its only app. Symbolic links (the
    /// disk image's Applications shortcut) don't count.
    private static func findApp(in folder: URL, appName: String) throws -> URL? {
        let apps = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])
            .filter { url in
                url.pathExtension == "app"
                    && (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            }
        return apps.first(where: { $0.lastPathComponent == "\(appName).app" }) ?? (apps.count == 1 ? apps[0] : nil)
    }

    /// URLSession downloads aren't quarantined, but make sure Gatekeeper
    /// doesn't treat the update as a fresh download.
    private static func removeQuarantine(from app: URL) {
        #if canImport(Darwin)
        let attribute = "com.apple.quarantine"
        removexattr(app.path, attribute, XATTR_NOFOLLOW)
        guard let enumerator = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) else { return }
        while let item = enumerator.nextObject() as? URL {
            removexattr(item.path, attribute, XATTR_NOFOLLOW)
        }
        #endif
    }
}
