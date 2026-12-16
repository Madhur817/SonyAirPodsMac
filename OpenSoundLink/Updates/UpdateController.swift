//
//  UpdateController.swift
//  OpenSoundLink
//
//  A self-updater with no framework: asks GitHub for the latest release of
//  the repository named by the `UpdateGitHubRepository` Info.plist key,
//  downloads the zip, verifies its SHA-256, unzips it with ditto, checks the
//  bundle identifier, version and code signature, swaps it in for the
//  running app and relaunches.
//
//  The only traffic is an anonymous read of the repository's latest public
//  release plus the download itself, with a User-Agent of just the app's
//  name and version: no token, account or personal data. Version and release logic lives in
//  UpdateVersion.swift, which is unit-tested.
//

import AppKit
import CryptoKit
import Foundation
import os

@MainActor
final class UpdateController: ObservableObject {

    @Published private(set) var phase: UpdatePhase = .idle
    /// When a check last got an answer from GitHub.
    @Published private(set) var lastCheckDate: Date?
    /// Check once a day in the background. Stored in UserDefaults; on by default.
    @Published var automaticallyChecksForUpdates: Bool {
        didSet {
            guard automaticallyChecksForUpdates != oldValue else { return }
            defaults.set(automaticallyChecksForUpdates, forKey: DefaultsKey.automaticChecks)
            if !automaticallyChecksForUpdates {
                scheduledCheck?.cancel()
            } else if started {
                scheduleCheck(after: UpdateSchedule.launchDelay)
            }
        }
    }

    /// The app's CFBundleName. Release assets are named after it
    /// (`ReleaseAssetNaming`), so renaming the app needs no change here.
    let appName: String
    /// The running app's CFBundleShortVersionString.
    let currentVersion: String
    /// The running app's CFBundleVersion (the CI run number for releases).
    let currentBuild: String
    /// "owner/repo", from the `UpdateGitHubRepository` Info.plist key.
    let repository: String?

    /// This build knows where to look for updates.
    var isConfigured: Bool { latestReleaseURL != nil }
    /// The repository's Releases page, for downloading by hand.
    var releasesPageURL: URL? { repository.flatMap(UpdateCheck.releasesPageURL(repository:)) }
    /// "Version 1.2.0 (42)", or without the build when there's none.
    var versionDescription: String {
        if currentBuild.isEmpty || currentBuild == currentVersion { return "Version \(currentVersion)" }
        return "Version \(currentVersion) (\(currentBuild))"
    }

    private let bundle: Bundle
    private let defaults: UserDefaults
    private let latestReleaseURL: URL?
    /// "<app name>/<version>": nothing about the user or this Mac.
    private let userAgent: String
    private let session: URLSession
    private let logger: Logger

    private var started = false
    private var reevaluationTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var scheduledCheck: Task<Void, Never>?

    private enum DefaultsKey {
        static let automaticChecks = "UpdatesCheckAutomatically"
        static let lastCheckDate = "UpdatesLastCheckDate"
        /// The newer version the last check found, so it's offered again after a relaunch.
        static let foundVersion = "UpdatesFoundVersion"
    }

    init(bundle: Bundle = .main, defaults: UserDefaults = .standard) {
        self.bundle = bundle
        self.defaults = defaults
        let bundleName = (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ""
        let name = bundleName.isEmpty ? bundle.bundleURL.deletingPathExtension().lastPathComponent : bundleName
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let agent = UpdateCheck.userAgent(appName: name, version: version)
        appName = name
        currentVersion = version
        currentBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        userAgent = agent
        session = URLSession(configuration: UpdateNetwork.configuration(userAgent: agent))
        logger = Logger(subsystem: bundle.bundleIdentifier ?? name, category: "Updates")
        let slug = (bundle.object(forInfoDictionaryKey: "UpdateGitHubRepository") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        repository = slug?.isEmpty == false ? slug : nil
        latestReleaseURL = slug.flatMap(UpdateCheck.latestReleaseURL(repository:))
        automaticallyChecksForUpdates = defaults.object(forKey: DefaultsKey.automaticChecks) as? Bool ?? true
        lastCheckDate = defaults.object(forKey: DefaultsKey.lastCheckDate) as? Date
    }

    // MARK: Scheduling

    /// Starts automatic checks: one about 15 s after launch if a day has
    /// passed since the last, then a look every few hours and after the Mac
    /// wakes. Call once, from `applicationDidFinishLaunching`.
    func start() {
        guard !started else { return }
        started = true
        guard isConfigured else {
            logger.info("No valid UpdateGitHubRepository in Info.plist; update checks are off")
            return
        }
        scheduleCheck(after: UpdateSchedule.launchDelay)

        let timer = Timer(timeInterval: UpdateSchedule.reevaluationInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor in self.checkIfDue() }
        }
        timer.tolerance = UpdateSchedule.reevaluationInterval / 10
        RunLoop.main.add(timer, forMode: .common)
        reevaluationTimer = timer

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor in self.scheduleCheck(after: UpdateSchedule.wakeDelay) }
        }
    }

    private func scheduleCheck(after delay: TimeInterval) {
        scheduledCheck?.cancel()
        scheduledCheck = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.checkIfDue()
        }
    }

    private func checkIfDue() {
        guard automaticallyChecksForUpdates, isConfigured else { return }
        switch phase {
        case .idle, .upToDate, .failed: break
        case .checking, .available, .downloading, .installing: return
        }
        guard UpdateSchedule.isCheckDue(lastCheck: lastCheckDate, now: Date(),
                                        foundVersion: defaults.string(forKey: DefaultsKey.foundVersion),
                                        currentVersion: currentVersion) else { return }
        checkForUpdates(userInitiated: false)
    }

    // MARK: Checking

    /// Asks GitHub for the latest release. A check the user started reports
    /// failures in `phase`; an automatic one fails quietly and retries later.
    func checkForUpdates(userInitiated: Bool = true) {
        guard !phase.isBusy else { return }
        guard let url = latestReleaseURL else {
            if userInitiated { phase = .failed(Self.message(for: UpdateCheckError.notConfigured)) }
            return
        }
        let previous = phase
        phase = .checking
        Task { [weak self] in
            await self?.performCheck(url: url, userInitiated: userInitiated, previous: previous)
        }
    }

    private func performCheck(url: URL, userInitiated: Bool, previous: UpdatePhase) async {
        do {
            let release = try await fetchLatestRelease(from: url)
            let outcome = try UpdateCheck.outcome(for: release, currentVersion: currentVersion, appName: appName)
            recordCheck()
            switch outcome {
            case .upToDate:
                defaults.removeObject(forKey: DefaultsKey.foundVersion)
                phase = .upToDate
            case .available(let update):
                logger.info("Update available: \(update.version.description, privacy: .public)")
                defaults.set(update.version.description, forKey: DefaultsKey.foundVersion)
                phase = .available(update)
            }
        } catch {
            let message = Self.message(for: error)
            logger.error("Update check failed: \(message, privacy: .public)")
            // "No releases" is an answer, not an outage: ask again tomorrow.
            if (error as? UpdateCheckError) == .noPublicReleases { recordCheck() }
            phase = userInitiated ? .failed(message) : previous
        }
    }

    private func recordCheck() {
        let now = Date()
        lastCheckDate = now
        defaults.set(now, forKey: DefaultsKey.lastCheckDate)
    }

    private func fetchLatestRelease(from url: URL) async throws -> GitHubRelease {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateCheckError.invalidResponse }
        if let failure = UpdateCheck.failure(statusCode: http.statusCode, headers: UpdateNetwork.headers(of: http)) {
            throw failure
        }
        do {
            return try GitHubRelease.decode(from: data)
        } catch {
            throw UpdateCheckError.invalidResponse
        }
    }

    // MARK: Installing

    /// Downloads and verifies the available update, replaces the running app
    /// with it and relaunches. If the app can't replace itself (translocated,
    /// or its folder isn't writable), shows the download in Finder instead.
    func installUpdate() {
        guard case .available(let update) = phase else { return }
        phase = .downloading(0)
        Task { [weak self] in await self?.performInstall(update) }
    }

    private func performInstall(_ update: AvailableUpdate) async {
        let appURL = bundle.bundleURL
        var workDirectory: URL?
        do {
            let work = try InstallSupport.makeWorkDirectory(near: appURL, appName: appName)
            workDirectory = work
            let archiveName = ReleaseAssetNaming.archiveName(appName: appName, version: update.version.description)
            let archive = try await download(update.archive, to: work.appendingPathComponent(archiveName))
            phase = .installing
            try await verifyChecksum(of: archive, for: update)
            let newApp = try await InstallSupport.extractApp(from: archive, appName: appName,
                                                             into: work.appendingPathComponent("Extracted", isDirectory: true))
            let newVersion = try UpdateCheck.validateDownloadedApp(
                info: try InstallSupport.infoDictionary(ofAppAt: newApp),
                bundleIdentifier: bundle.bundleIdentifier ?? "",
                currentVersion: currentVersion
            )
            if let problem = try await InstallSupport.codeSignatureProblem(of: newApp) {
                logger.error("codesign --verify failed: \(problem, privacy: .public)")
                throw UpdateInstallError.invalidSignature
            }

            if let blocker = installBlocker(for: appURL) {
                handOver(archive, version: newVersion, workDirectory: work, reason: blocker.reason, advice: blocker.advice)
                return
            }
            let installedURL: URL
            do {
                installedURL = try FileManager.default.replaceItemAt(appURL, withItemAt: newApp, backupItemName: nil,
                                                                     options: .usingNewMetadataOnly) ?? appURL
            } catch {
                logger.error("Replacing the app failed: \(error.localizedDescription, privacy: .public)")
                handOver(archive, version: newVersion, workDirectory: work,
                         reason: "macOS didn't let \(appName) replace itself.",
                         advice: "Quit \(appName), then replace it with the new version.")
                return
            }
            InstallSupport.removeItem(at: work)
            logger.info("Installed \(newVersion.description, privacy: .public); relaunching")
            relaunch(installedURL, version: newVersion)
        } catch {
            if let work = workDirectory { InstallSupport.removeItem(at: work) }
            let message = Self.message(for: error)
            logger.error("Update failed: \(message, privacy: .public)")
            phase = .failed(message)
        }
    }

    private func download(_ asset: GitHubRelease.Asset, to destination: URL) async throws -> URL {
        var request = URLRequest(url: asset.browserDownloadURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 60)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let download = FileDownload(destination: destination, expectedBytes: Int64(asset.size)) { [weak self] fraction in
            Task { @MainActor [weak self] in self?.showDownloadProgress(fraction) }
        }
        return try await download.run(request, configuration: UpdateNetwork.configuration(userAgent: userAgent))
    }

    private func showDownloadProgress(_ fraction: Double) {
        guard case .downloading = phase else { return }
        phase = .downloading(fraction)
    }

    /// Checks the archive against the release's `.sha256` file and the digest
    /// GitHub reports for the asset, whichever exist.
    private func verifyChecksum(of archive: URL, for update: AvailableUpdate) async throws {
        var expected: [String] = []
        if let checksumAsset = update.checksum {
            expected.append(try await fetchExpectedDigest(from: checksumAsset, archiveName: update.archive.name))
        }
        if let digest = update.archive.sha256 { expected.append(digest) }
        guard !expected.isEmpty else {
            logger.info("The release has no checksum; relying on the zip's CRCs and the code signature")
            return
        }
        let actual = try await InstallSupport.sha256(of: archive)
        guard expected.allSatisfy({ $0 == actual }) else { throw UpdateInstallError.checksumMismatch }
    }

    private func fetchExpectedDigest(from asset: GitHubRelease.Asset, archiveName: String) async throws -> String {
        var request = URLRequest(url: asset.browserDownloadURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= 64 * 1024,
              let digest = SHA256Checksum.expectedDigest(in: String(decoding: data, as: UTF8.self), for: archiveName)
        else {
            throw UpdateInstallError.checksumUnavailable
        }
        return digest
    }

    /// Why the running copy can't be replaced in place, if it can't.
    private func installBlocker(for appURL: URL) -> (reason: String, advice: String)? {
        if UpdateCheck.isTranslocated(path: appURL.path) {
            return ("macOS is running this copy from a temporary, read-only location because it was opened from its download folder.",
                    "Move the new version to your Applications folder and open it from there.")
        }
        let fileManager = FileManager.default
        let folder = appURL.deletingLastPathComponent()
        if !fileManager.isWritableFile(atPath: folder.path) || !fileManager.isWritableFile(atPath: appURL.path) {
            return ("\(appName) can't replace itself in “\(folder.lastPathComponent)” (no write permission).",
                    "Quit \(appName), then replace it with the new version.")
        }
        return nil
    }

    /// Puts the verified zip in Downloads (or leaves it where it is if that
    /// isn't allowed), selects it in Finder and explains what to do.
    private func handOver(_ archive: URL, version: SemanticVersion, workDirectory: URL, reason: String, advice: String) {
        let revealed = InstallSupport.moveToDownloads(archive)
        if revealed != archive { InstallSupport.removeItem(at: workDirectory) }
        NSWorkspace.shared.activateFileViewerSelecting([revealed])
        phase = .failed("\(reason) Version \(version) was downloaded and is selected in Finder. \(advice)")
    }

    private func relaunch(_ appURL: URL, version: SemanticVersion) {
        // A detached shell waits (a minute at most) for this process to exit,
        // then opens the new copy.
        let script = """
            i=0
            while /bin/kill -0 "$1" 2>/dev/null && [ "$i" -lt 600 ]; do /bin/sleep 0.1; i=$((i + 1)); done
            /usr/bin/open "$2"
            """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), appURL.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
        } catch {
            logger.error("Couldn't start the relaunch helper: \(error.localizedDescription, privacy: .public)")
            phase = .failed("Version \(version) is installed. Quit and reopen \(appName) to start using it.")
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: Helpers

    private static func message(for error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return "You're offline. Connect to the internet and try again."
            case .timedOut:
                return "GitHub didn't respond in time. Try again later."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "Couldn't reach GitHub. Check your connection and try again."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return "Couldn't make a secure connection to GitHub."
            default:
                return error.localizedDescription
            }
        }
        if let error = error as? LocalizedError, let description = error.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}

// MARK: - Networking

private enum UpdateNetwork {
    /// No cookies, no cache, nothing persisted.
    static func configuration(userAgent: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 10 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        return configuration
    }

    static func headers(of response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String { headers[key] = "\(value)" }
        }
        return headers
    }
}

/// One download with progress. The session keeps this delegate alive until
/// the task finishes; its state is only touched on the session's serial
/// delegate queue.
private final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let expectedBytes: Int64
    private let onProgress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?
    private var reportedFraction = -1.0

    init(destination: URL, expectedBytes: Int64, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.expectedBytes = expectedBytes
        self.onProgress = onProgress
    }

    func run(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            session.downloadTask(with: request).resume()
            session.finishTasksAndInvalidate()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes
        guard total > 0 else { return }
        let fraction = min(1, Double(totalBytesWritten) / Double(total))
        guard fraction - reportedFraction >= 0.01 || (fraction >= 1 && reportedFraction < 1) else { return }
        reportedFraction = fraction
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is deleted when this returns, so move it now.
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            result = .failure(UpdateInstallError.downloadFailed(statusCode: http.statusCode))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            result = .success(destination)
        } catch {
            result = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcome: Result<URL, Error>
        if let error = error {
            outcome = .failure(error)
        } else {
            outcome = result ?? .failure(UpdateInstallError.downloadFailed(statusCode: nil))
        }
        continuation?.resume(with: outcome)
        continuation = nil
    }
}

// MARK: - File work

/// Blocking file and process work, run off the main thread.
private enum InstallSupport {

    /// A scratch folder on the app's volume, so the final swap is a rename.
    static func makeWorkDirectory(near appURL: URL, appName: String) throws -> URL {
        let fileManager = FileManager.default
        if let directory = try? fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: appURL, create: true) {
            return directory
        }
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("\(appName)-Update-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func sha256(of file: URL) async throws -> String {
        try await background {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Unzips with `ditto -x -k` and returns the app inside: `<appName>.app`,
    /// else the archive's only app (e.g. one that has since been renamed).
    static func extractApp(from archive: URL, appName: String, into directory: URL) async throws -> URL {
        try await background {
            let fileManager = FileManager.default
            try? fileManager.removeItem(at: directory)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let result = try run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path])
            guard result.status == 0 else { throw UpdateInstallError.extractionFailed(result.output) }
            let apps = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "app" }
            guard let app = apps.first(where: { $0.lastPathComponent == "\(appName).app" })
                    ?? (apps.count == 1 ? apps[0] : nil) else {
                throw UpdateInstallError.appNotFound
            }
            removeQuarantine(from: app)
            return app
        }
    }

    static func infoDictionary(ofAppAt app: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw UpdateInstallError.appNotFound
        }
        return info
    }

    /// `codesign --verify`'s complaint, or nil if the signature is intact.
    /// A broken signature would stop the new copy from launching at all.
    static func codeSignatureProblem(of app: URL) async throws -> String? {
        try await background {
            let result = try run("/usr/bin/codesign", ["--verify", "--deep", app.path])
            return result.status == 0 ? nil : result.output
        }
    }

    /// Moves `file` into Downloads (adding " 2", " 3"… if the name is taken).
    /// Returns where the file is: still `file` if Downloads isn't accessible.
    static func moveToDownloads(_ file: URL) -> URL {
        let fileManager = FileManager.default
        guard let downloads = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return file }
        let baseName = file.deletingPathExtension().lastPathComponent
        let pathExtension = file.pathExtension
        var target = downloads.appendingPathComponent(file.lastPathComponent)
        var counter = 2
        while fileManager.fileExists(atPath: target.path) {
            target = downloads.appendingPathComponent("\(baseName) \(counter).\(pathExtension)")
            counter += 1
        }
        do {
            try fileManager.moveItem(at: file, to: target)
            return target
        } catch {
            return file
        }
    }

    static func removeItem(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Private

    private struct ProcessResult {
        let status: Int32
        let output: String
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return ProcessResult(status: process.terminationStatus, output: output)
    }

    /// URLSession downloads aren't quarantined, but make sure Gatekeeper
    /// doesn't treat the update as a fresh download.
    private static func removeQuarantine(from app: URL) {
        let attribute = "com.apple.quarantine"
        removexattr(app.path, attribute, XATTR_NOFOLLOW)
        guard let enumerator = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) else { return }
        while let item = enumerator.nextObject() as? URL {
            removexattr(item.path, attribute, XATTR_NOFOLLOW)
        }
    }

    private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
