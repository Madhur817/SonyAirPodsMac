//
//  ApplicationMover.swift
//  OpenSoundLink
//
//  Offers to move the app to /Applications when it's opened from anywhere
//  else (Downloads, the disk image, a translocated copy), like apps that use
//  LetsMove: from there it can update itself, and macOS stops running it from
//  a temporary read-only copy. The decisions live in InstallLocation.swift.
//
//  Runs at the very start of launch, before this copy asks other running
//  copies to quit, so an installed copy keeps the headset while the alert is
//  up. When the user moves the app, this copy quits and a helper opens the
//  moved one once it's gone; that one then starts normally.
//

import AppKit
import os

@MainActor
enum ApplicationMover {

    /// UserDefaults key for "Don't ask again".
    static let suppressionKey = "moveToApplicationsSuppressed"

    private static let applicationsFolder = URL(fileURLWithPath: "/Applications", isDirectory: true)
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "OpenSoundLink", category: "Install")

    /// Asks whether to move the app to /Applications when that makes sense.
    /// Returns true when a helper will open the copy in /Applications once
    /// this process exits: the caller should then quit right away, without
    /// starting anything.
    static func offerMoveIfNeeded() -> Bool {
        #if DEBUG
        return false
        #else
        let defaults = UserDefaults.standard
        let fileManager = FileManager.default
        let bundle = Bundle.main
        let runningURL = bundle.bundleURL.standardizedFileURL
        let originalURL = originalURL(ofTranslocated: runningURL) ?? runningURL
        let destination = applicationsFolder.appendingPathComponent(runningURL.lastPathComponent)

        var existing = InstallLocation.ExistingCopy.none
        if fileManager.fileExists(atPath: destination.path) {
            let info = NSDictionary(contentsOf: destination.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
            existing = .app(bundleIdentifier: info?["CFBundleIdentifier"] as? String,
                            version: info?["CFBundleShortVersionString"] as? String)
        }
        var canWrite = fileManager.isWritableFile(atPath: applicationsFolder.path)
        if existing != .none { canWrite = canWrite && fileManager.isWritableFile(atPath: destination.path) }

        let currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let plan = InstallLocation.plan(originalPath: originalURL.path,
                                        homeDirectory: NSHomeDirectory(),
                                        askingSuppressed: defaults.bool(forKey: suppressionKey),
                                        bundleIdentifier: bundle.bundleIdentifier ?? "",
                                        currentVersion: currentVersion,
                                        existing: existing,
                                        canWriteDestination: canWrite)
        let name = AppInfo.name

        switch plan {
        case .stay:
            return false

        case .offerMove(let replacing):
            let alert = makeAlert(
                "Move \(name) to your Applications folder?",
                "\(name) is running from outside the Applications folder, so it can't update itself."
                    + (replacing ? " The older copy already in Applications will be replaced." : ""),
                buttons: ["Move to Applications", "Not Now"])
            let response = run(alert)
            guard response == .alertFirstButtonReturn else { return false }
            return move(runningURL, original: originalURL, to: destination)

        case .offerOpenExisting(let version):
            let alert = makeAlert(
                "A newer \(name) is already installed",
                "Version \(version) is in your Applications folder; this copy is \(currentVersion). "
                    + "Open the installed version instead? You can then throw this copy away.",
                buttons: ["Open Version \(version)", "Keep Using This Copy"])
            guard run(alert) == .alertFirstButtonReturn else { return false }
            return launchAfterExit(destination, detaching: nil)

        case .cannotMove(let obstacle):
            let reason: String
            switch obstacle {
            case .notWritable:
                reason = "You don't have permission to change the Applications folder. Drag \(name) there in Finder "
                    + "(macOS may ask for an administrator password), then open it from there."
            case .existingItemNotReplaceable:
                reason = "The Applications folder already has an item called “\(destination.lastPathComponent)” "
                    + "that \(name) can't safely replace. Sort it out in Finder, then move \(name) there."
            }
            let alert = makeAlert("\(name) can't move itself to Applications", reason,
                                  buttons: ["Show in Finder", "OK"])
            if run(alert) == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([originalURL])
            }
            return false
        }
        #endif
    }

    // MARK: Alerts

    private static func makeAlert(_ message: String, _ information: String, buttons: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = information
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        return alert
    }

    /// Shows the alert in front of other apps; remembers "Don't ask again".
    private static func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: suppressionKey)
        }
        return response
    }

    // MARK: Moving

    /// Copies the running app to `destination` (replacing the copy there,
    /// which `plan` has cleared), throws away the copy it was started from,
    /// and has the moved app opened once this copy quits. Returns false, after saying why,
    /// if the copy failed; nothing has changed then.
    private static func move(_ runningURL: URL, original: URL, to destination: URL) -> Bool {
        let fileManager = FileManager.default
        // A disk image can't be changed: eject it instead of trashing the app on it.
        let diskImage = diskImageMountPoint(containing: original)
        quitCopies(at: destination)

        // Copy next to the destination first, so the final step is a rename.
        // The translocated copy is read-only but readable; copying from it is
        // what LetsMove does too.
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent)-\(UUID().uuidString)")
        do {
            try fileManager.copyItem(at: runningURL, to: staging)
            // The user already let this copy run. Without this, macOS would
            // keep translocating the moved app (only Finder moves lift it).
            removeQuarantine(from: staging)
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
            } else {
                try fileManager.moveItem(at: staging, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: staging)
            logger.error("Moving to Applications failed: \(error.localizedDescription, privacy: .public)")
            let alert = NSAlert()
            alert.messageText = "Couldn't move \(AppInfo.name) to Applications"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return false
        }
        logger.info("Moved to \(destination.path, privacy: .public)")

        if diskImage == nil && original.standardizedFileURL != destination.standardizedFileURL {
            do {
                try fileManager.trashItem(at: original, resultingItemURL: nil)
            } catch {
                logger.error("Couldn't trash \(original.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return launchAfterExit(destination, detaching: diskImage)
    }

    /// Asks a copy running from `destination` to quit (it would otherwise be
    /// replaced under its feet), waiting up to 5 s before forcing it.
    private static func quitCopies(at destination: URL) {
        let target = destination.resolvingSymlinksInPath().standardizedFileURL
        let running = NSWorkspace.shared.runningApplications.filter {
            $0 != NSRunningApplication.current
                && $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target
        }
        guard !running.isEmpty else { return }
        running.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && running.contains(where: { !$0.isTerminated }) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        running.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
    }

    /// A detached shell waits (a minute at most) for this process to exit,
    /// ejects the disk image the app came from, if any, and opens `appURL`.
    /// Returns false if the helper couldn't start.
    private static func launchAfterExit(_ appURL: URL, detaching mountPoint: String?) -> Bool {
        let script = """
            i=0
            while /bin/kill -0 "$1" 2>/dev/null && [ "$i" -lt 600 ]; do /bin/sleep 0.1; i=$((i + 1)); done
            if [ -n "$3" ]; then /usr/bin/hdiutil detach -quiet "$3" || true; fi
            /usr/bin/open "$2"
            """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier),
                            appURL.path, mountPoint ?? ""]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
        } catch {
            logger.error("Couldn't start the relaunch helper: \(error.localizedDescription, privacy: .public)")
            return false
        }
        return true
    }

    // MARK: System helpers

    /// Where a translocated app really is (e.g. ~/Downloads/OpenSoundLink.app),
    /// via the Security framework's SecTranslocateCreateOriginalPathForURL. It
    /// isn't in the public headers, so it's looked up at run time, as LetsMove
    /// does. Nil when `url` isn't translocated or the lookup fails.
    private static func originalURL(ofTranslocated url: URL) -> URL? {
        guard UpdateCheck.isTranslocated(path: url.path),
              let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let symbol = dlsym(handle, "SecTranslocateCreateOriginalPathForURL") else { return nil }
        typealias CreateOriginalPath = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        let createOriginalPath = unsafeBitCast(symbol, to: CreateOriginalPath.self)
        guard let original = createOriginalPath(url as CFURL, nil)?.takeRetainedValue() else { return nil }
        return (original as URL).standardizedFileURL
    }

    /// The mount point of the disk image `url` is on, asked of `hdiutil info`.
    private static func diskImageMountPoint(containing url: URL) -> String? {
        guard url.path.hasPrefix("/Volumes/"),
              let output = runTool("/usr/bin/hdiutil", ["info", "-plist"]) else { return nil }
        return InstallLocation.diskImageMountPoint(containing: url.path, hdiutilInfo: output)
    }

    private static func removeQuarantine(from url: URL) {
        _ = runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", url.path])
    }

    /// Runs a tool and returns its standard output, or nil if it failed.
    private static func runTool(_ path: String, _ arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}
