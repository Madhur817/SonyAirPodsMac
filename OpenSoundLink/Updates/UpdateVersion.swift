//
//  UpdateVersion.swift
//  OpenSoundLink
//
//  The pure logic behind the self-updater: semantic versions, the GitHub
//  release model, picking the downloads among a release's assets (the disk
//  image first, then the zip), reading
//  `shasum -a 256` files, mapping GitHub API failures to messages and
//  validating a downloaded app before it's installed.
//
//  Foundation only and no I/O, so it's also built as the SwiftPM target
//  UpdateCore and unit-tested on Linux. UpdateController.swift does the
//  networking and file work.
//

import Foundation

// MARK: - Semantic version

/// A version such as `1.2.3`, `v1.2` or `1.2.3-beta.1`.
///
/// Ordering follows Semantic Versioning 2.0: major, minor and patch compare
/// numerically, a pre-release sorts before its release, pre-release
/// identifiers compare numerically when both are numbers and in ASCII order
/// otherwise (numbers first), and more identifiers win a tie. Build metadata
/// (`+…`) is kept for display but ignored by comparison and equality.
struct SemanticVersion: Comparable, Hashable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    /// Pre-release identifiers, e.g. `["beta", "1"]`; empty for a release.
    let preRelease: [String]
    let buildMetadata: String?

    init(major: Int, minor: Int = 0, patch: Int = 0, preRelease: [String] = [], buildMetadata: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        // "01" and "1" are the same identifier; keep == consistent with <.
        self.preRelease = preRelease.map { Self.numericValue($0).map(String.init) ?? $0 }
        self.buildMetadata = buildMetadata
    }

    /// Parses `1`, `1.2` or `1.2.3`, optionally prefixed with `v` and followed
    /// by `-<pre-release>` and/or `+<build>`. A missing minor or patch is 0.
    init?(_ string: String) {
        var text = Substring(string.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.first == "v" || text.first == "V" { text = text.dropFirst() }

        var build: String?
        if let plus = text.firstIndex(of: "+") {
            let metadata = text[text.index(after: plus)...]
            guard Self.isValidIdentifierList(metadata) else { return nil }
            build = String(metadata)
            text = text[..<plus]
        }

        var preRelease: [String] = []
        if let dash = text.firstIndex(of: "-") {
            let identifiers = text[text.index(after: dash)...]
            guard Self.isValidIdentifierList(identifiers) else { return nil }
            preRelease = identifiers.split(separator: ".").map(String.init)
            text = text[..<dash]
        }

        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard let value = Self.numericValue(part) else { return nil }
            numbers.append(value)
        }
        while numbers.count < 3 { numbers.append(0) }
        self.init(major: numbers[0], minor: numbers[1], patch: numbers[2],
                  preRelease: preRelease, buildMetadata: build)
    }

    var isPreRelease: Bool { !preRelease.isEmpty }

    var description: String {
        var text = "\(major).\(minor).\(patch)"
        if !preRelease.isEmpty { text += "-" + preRelease.joined(separator: ".") }
        if let buildMetadata = buildMetadata { text += "+" + buildMetadata }
        return text
    }

    static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        lhs.major == rhs.major && lhs.minor == rhs.minor && lhs.patch == rhs.patch
            && lhs.preRelease == rhs.preRelease
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(major)
        hasher.combine(minor)
        hasher.combine(patch)
        hasher.combine(preRelease)
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        // 1.2.0-beta < 1.2.0
        if lhs.preRelease.isEmpty != rhs.preRelease.isEmpty { return !lhs.preRelease.isEmpty }
        for (left, right) in zip(lhs.preRelease, rhs.preRelease) where left != right {
            switch (numericValue(left), numericValue(right)) {
            case let (leftNumber?, rightNumber?): return leftNumber < rightNumber
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): return left.utf8.lexicographicallyPrecedes(right.utf8)
            }
        }
        return lhs.preRelease.count < rhs.preRelease.count
    }

    /// The value of an all-ASCII-digit string, else nil.
    private static func numericValue<S: StringProtocol>(_ text: S) -> Int? {
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return Int(text)
    }

    /// Dot-separated, non-empty identifiers of `[0-9A-Za-z-]`.
    private static func isValidIdentifierList(_ text: Substring) -> Bool {
        guard !text.isEmpty else { return false }
        return text.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { identifier in
            !identifier.isEmpty && identifier.utf8.allSatisfy { byte in
                (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte)
                    || (0x61...0x7A).contains(byte) || byte == 0x2D
            }
        }
    }
}

// MARK: - Release asset names

/// How a release's files are named, in one place: the release workflow builds
/// the same names from its `APP_NAME` variable, and the app passes its own
/// CFBundleName, so renaming the app doesn't touch this file.
enum ReleaseAssetNaming {
    /// `<appName>-<version>.zip`, e.g. `OpenSoundLink-1.2.0.zip`.
    static func archiveName(appName: String, version: String) -> String {
        "\(appName)-\(version).zip"
    }

    /// `<appName>-<version>.dmg`, e.g. `OpenSoundLink-1.2.0.dmg`: the disk
    /// image people download by hand, and what the updater tries first.
    static func diskImageName(appName: String, version: String) -> String {
        "\(appName)-\(version).dmg"
    }

    /// `<archive>.sha256`, holding `shasum -a 256 <archive>` output (the
    /// same for the disk image: `<dmg>.sha256`).
    static func checksumName(archiveName: String) -> String {
        "\(archiveName).sha256"
    }
}

// MARK: - GitHub release

/// The parts of GitHub's release object (`GET /repos/{owner}/{repo}/releases/latest`)
/// that the updater uses.
struct GitHubRelease: Codable, Equatable {

    struct Asset: Codable, Equatable {
        let name: String
        let browserDownloadURL: URL
        /// Bytes.
        let size: Int
        /// `sha256:<hex>`, computed by GitHub for assets uploaded since mid-2025.
        let digest: String?

        init(name: String, browserDownloadURL: URL, size: Int, digest: String? = nil) {
            self.name = name
            self.browserDownloadURL = browserDownloadURL
            self.size = size
            self.digest = digest
        }

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
            case digest
        }

        /// The lowercase hex SHA-256 from `digest`, if GitHub provided one.
        var sha256: String? {
            guard let digest = digest, digest.lowercased().hasPrefix("sha256:") else { return nil }
            let hex = String(digest.dropFirst("sha256:".count)).lowercased()
            return SHA256Checksum.isHexDigest(hex) ? hex : nil
        }
    }

    let tagName: String
    let name: String?
    /// Release notes, in Markdown.
    let body: String?
    let htmlURL: URL
    let draft: Bool
    let prerelease: Bool
    let publishedAt: Date?
    let assets: [Asset]

    init(tagName: String, name: String? = nil, body: String? = nil, htmlURL: URL,
         draft: Bool = false, prerelease: Bool = false, publishedAt: Date? = nil, assets: [Asset] = []) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.draft = draft
        self.prerelease = prerelease
        self.publishedAt = publishedAt
        self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decode(String.self, forKey: .tagName)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        htmlURL = try container.decode(URL.self, forKey: .htmlURL)
        draft = try container.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        // A date in an unexpected format shouldn't hide the release.
        let published = try? container.decodeIfPresent(String.self, forKey: .publishedAt)
        publishedAt = published.flatMap(Self.date(fromISO8601:))
        assets = try container.decodeIfPresent([Asset].self, forKey: .assets) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tagName, forKey: .tagName)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(body, forKey: .body)
        try container.encode(htmlURL, forKey: .htmlURL)
        try container.encode(draft, forKey: .draft)
        try container.encode(prerelease, forKey: .prerelease)
        try container.encodeIfPresent(publishedAt.map { ISO8601DateFormatter().string(from: $0) },
                                      forKey: .publishedAt)
        try container.encode(assets, forKey: .assets)
    }

    /// Decodes the API's JSON.
    static func decode(from data: Data) throws -> GitHubRelease {
        try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    /// `2026-12-01T10:00:40Z`, with or without fractional seconds.
    static func date(fromISO8601 text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// The version the tag names (`v1.2.0` → 1.2.0), if it is one.
    var version: SemanticVersion? { SemanticVersion(tagName) }

    /// Assets downloadable over HTTPS. Any other URL (http, file…) is ignored,
    /// whatever the release JSON says.
    private var secureAssets: [Asset] {
        assets.filter { $0.browserDownloadURL.scheme?.lowercased() == "https" }
    }

    /// The app download for the app called `appName` (its CFBundleName):
    /// `<appName>-<version>.zip` as the release workflow names it, else
    /// another `.zip` whose name contains `appName`, else the release's only
    /// `.zip` (so a copy from before a rename still finds the renamed
    /// archive). Debug-symbol archives are never picked.
    func appArchive(appName: String) -> Asset? {
        appAsset(appName: appName, kind: .zipArchive)
    }

    /// The disk image for the app called `appName`, chosen like the zip:
    /// `<appName>-<version>.dmg`, else another `.dmg` whose name contains
    /// `appName`, else the release's only `.dmg`.
    func appDiskImage(appName: String) -> Asset? {
        appAsset(appName: appName, kind: .diskImage)
    }

    /// What the updater can install from, in the order to try them: the disk
    /// image, then the zip. Empty when the release has neither (over HTTPS).
    func updateDownloads(appName: String) -> [UpdateDownload] {
        UpdatePackageKind.preferenceOrder.compactMap { kind in
            appAsset(appName: appName, kind: kind).map {
                UpdateDownload(kind: kind, asset: $0, checksum: checksumAsset(for: $0))
            }
        }
    }

    /// The checksum file published for `archive` (a zip or a disk image):
    /// `<archive>.sha256` (what the release workflow uploads),
    /// `<archive minus .zip/.dmg>.sha256`, or `SHA256SUMS`.
    func checksumAsset(for archive: Asset) -> Asset? {
        let lowercased = archive.name.lowercased()
        let baseName = lowercased.hasSuffix(".zip") || lowercased.hasSuffix(".dmg")
            ? String(archive.name.dropLast(4)) : archive.name
        let candidates = [ReleaseAssetNaming.checksumName(archiveName: archive.name), "\(baseName).sha256",
                          "SHA256SUMS", "SHA256SUMS.txt"]
        for candidate in candidates.map({ $0.lowercased() }) {
            if let asset = secureAssets.first(where: { $0.name.lowercased() == candidate }) { return asset }
        }
        return nil
    }

    private func appAsset(appName: String, kind: UpdatePackageKind) -> Asset? {
        var versionTexts = [Self.versionText(ofTag: tagName)]
        if let version = version, !versionTexts.contains(version.description) {
            versionTexts.append(version.description)
        }
        for text in versionTexts {
            let expected = kind.assetName(appName: appName, version: text).lowercased()
            if let asset = secureAssets.first(where: { $0.name.lowercased() == expected }) { return asset }
        }
        let candidates = secureAssets.filter {
            let name = $0.name.lowercased()
            return name.hasSuffix(kind.fileExtension) && !name.contains("dsym")
        }
        let named = candidates.filter { !appName.isEmpty && $0.name.lowercased().contains(appName.lowercased()) }
        let tagVersion = versionTexts[0]
        return named.first { !tagVersion.isEmpty && $0.name.contains(tagVersion) }
            ?? named.first
            ?? (candidates.count == 1 ? candidates[0] : nil)
    }

    private static func versionText(ofTag tag: String) -> String {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.first == "v" || trimmed.first == "V" { return String(trimmed.dropFirst()) }
        return trimmed
    }
}

// MARK: - Checksums

enum SHA256Checksum {

    /// The lowercase hex SHA-256 for `fileName` in a checksum file.
    ///
    /// Reads `shasum -a 256` / `sha256sum` lines (`<hex>  <name>`, or
    /// `<hex> *<name>` in binary mode), BSD-style `SHA256 (<name>) = <hex>`
    /// lines and bare hashes; blank lines and `#` comments are skipped. A file
    /// with a single entry is used whatever name it lists, since it's paired
    /// with the archive by its own asset name; with several entries, the one
    /// naming `fileName` (compared case-insensitively, directories ignored) wins.
    static func expectedDigest(in text: String, for fileName: String) -> String? {
        let entries = text.split(whereSeparator: \.isNewline).compactMap(entry(from:))
        if entries.count == 1 { return entries[0].digest }
        let wanted = fileName.lowercased()
        return entries.first { entry in
            guard let name = entry.name else { return false }
            let lastComponent = name.split(separator: "/").last.map(String.init) ?? name
            return lastComponent.lowercased() == wanted
        }?.digest
    }

    /// 64 hexadecimal characters.
    static func isHexDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
        }
    }

    private static func entry(from line: Substring) -> (digest: String, name: String?)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }

        // BSD / `shasum --tag` / OpenSSL: "SHA256 (name) = hex", "SHA2-256(name)= hex"
        if trimmed.uppercased().hasPrefix("SHA") {
            guard let open = trimmed.firstIndex(of: "("),
                  let close = trimmed.lastIndex(of: ")"), open < close else { return nil }
            let rest = trimmed[trimmed.index(after: close)...].drop(while: { $0 == " " })
            guard rest.first == "=" else { return nil }
            let digest = rest.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
            guard isHexDigest(digest) else { return nil }
            return (digest, String(trimmed[trimmed.index(after: open)..<close]))
        }

        // GNU / shasum: "hex  name" (text mode) or "hex *name" (binary mode)
        let digestEnd = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) ?? trimmed.endIndex
        let digest = trimmed[..<digestEnd].lowercased()
        guard isHexDigest(digest) else { return nil }
        var name = trimmed[digestEnd...].drop(while: { $0 == " " || $0 == "\t" })
        if name.first == "*" { name = name.dropFirst() }
        return (digest, name.isEmpty ? nil : String(name))
    }
}

// MARK: - Downloads

/// The two forms a release ships the app in.
enum UpdatePackageKind: String, Equatable, CaseIterable {
    /// `<app>-<version>.dmg`: mounted read-only, the app copied out.
    case diskImage
    /// `<app>-<version>.zip`: what every copy before 1.3.0 installs from.
    case zipArchive

    /// The disk image first; the zip is the fallback while releases carry it.
    static let preferenceOrder: [UpdatePackageKind] = [.diskImage, .zipArchive]

    /// `.dmg` or `.zip`.
    var fileExtension: String {
        switch self {
        case .diskImage: return ".dmg"
        case .zipArchive: return ".zip"
        }
    }

    /// For log lines: "disk image" or "zip".
    var displayName: String {
        switch self {
        case .diskImage: return "disk image"
        case .zipArchive: return "zip"
        }
    }

    /// The name the release workflow gives this asset.
    func assetName(appName: String, version: String) -> String {
        switch self {
        case .diskImage: return ReleaseAssetNaming.diskImageName(appName: appName, version: version)
        case .zipArchive: return ReleaseAssetNaming.archiveName(appName: appName, version: version)
        }
    }
}

/// One way to install an update: a release asset and its checksum file.
struct UpdateDownload: Equatable {
    let kind: UpdatePackageKind
    let asset: GitHubRelease.Asset
    /// The `.sha256` file published with the asset, if any.
    let checksum: GitHubRelease.Asset?

    /// The name to save the download under: the workflow's name for the
    /// version, whatever the asset is called.
    func localFileName(appName: String, version: SemanticVersion) -> String {
        kind.assetName(appName: appName, version: version.description)
    }
}

/// Which download to try, and what to report when none worked.
enum UpdateInstallPlan {

    /// The download to try after the ones in `failed` failed: the next in
    /// `downloads` (the disk image, then the zip), or nil when none is left.
    static func nextDownload(in downloads: [UpdateDownload], after failed: [UpdateDownload]) -> UpdateDownload? {
        downloads.first { !failed.contains($0) }
    }

    /// The error to show once every download failed: the last one's (the
    /// zip's, when there is one, since that path has the longest record),
    /// or `noDownload` when there was nothing to try.
    static func errorToReport(_ failures: [(UpdateDownload, Error)]) -> Error {
        failures.last?.1 ?? UpdateInstallError.noDownload
    }
}

// MARK: - Check results

/// A newer release the updater can install.
struct AvailableUpdate: Equatable {
    let version: SemanticVersion
    let tagName: String
    /// The release's name, or "Version x.y.z".
    let title: String
    /// Release notes as short plain text (`ReleaseNotes.plainSummary`).
    let notesSummary: String
    let releasePageURL: URL
    let publishedAt: Date?
    /// What to install from, in order (`GitHubRelease.updateDownloads`).
    /// Empty when the release has no usable disk image or zip: then the
    /// release page is offered for downloading by hand.
    let downloads: [UpdateDownload]

    /// There's something the updater can install by itself.
    var canInstall: Bool { !downloads.isEmpty }
}

enum UpdateCheckOutcome: Equatable {
    case upToDate
    case available(AvailableUpdate)
}

/// What the updater is doing; drives the settings UI.
enum UpdatePhase: Equatable {
    case idle
    case checking
    case upToDate
    case available(AvailableUpdate)
    /// Download progress, 0…1.
    case downloading(Double)
    case installing
    case failed(String)

    /// A check, download or install is running, so another can't start.
    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing: return true
        case .idle, .upToDate, .available, .failed: return false
        }
    }
}

enum UpdateCheckError: Error, Equatable, LocalizedError {
    /// Info.plist has no valid `UpdateGitHubRepository` ("owner/repo").
    case notConfigured
    /// 404: the repository hasn't published a release (or isn't public).
    case noPublicReleases
    /// GitHub allows 60 anonymous API requests an hour per IP address.
    case rateLimited(retryAfterMinutes: Int?)
    case httpStatus(Int)
    case invalidResponse
    case unrecognizedVersion(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Updates aren't set up for this build."
        case .noPublicReleases:
            return "No public releases found. Updates appear here once a release is published."
        case .rateLimited(let minutes?):
            return "GitHub's rate limit was reached. Try again in \(minutes) minute\(minutes == 1 ? "" : "s")."
        case .rateLimited(nil):
            return "GitHub's rate limit was reached. Try again later."
        case .httpStatus(let code) where code >= 500:
            return "GitHub is having problems (HTTP \(code)). Try again later."
        case .httpStatus(let code):
            return "GitHub refused the update check (HTTP \(code))."
        case .invalidResponse:
            return "GitHub sent a response the updater couldn't read."
        case .unrecognizedVersion(let text):
            return "“\(text)” isn't a version number the updater understands."
        }
    }
}

enum UpdateInstallError: Error, Equatable, LocalizedError {
    case downloadFailed(statusCode: Int?)
    case checksumUnavailable
    case checksumMismatch
    case extractionFailed(String)
    /// hdiutil couldn't mount the disk image (or timed out).
    case diskImageFailed(String)
    case appNotFound
    case wrongBundleIdentifier(String?)
    case notNewer(String?)
    case invalidSignature
    /// The release has neither a disk image nor a zip to install from.
    case noDownload

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let status?):
            return "The download failed (HTTP \(status))."
        case .downloadFailed(nil):
            return "The download failed."
        case .checksumUnavailable:
            return "Couldn't read the release's checksum file, so the update wasn't installed."
        case .checksumMismatch:
            return "The download doesn't match its published checksum, so it wasn't installed."
        case .extractionFailed(let detail):
            return detail.isEmpty ? "Couldn't unzip the download." : "Couldn't unzip the download: \(detail)"
        case .diskImageFailed(let detail):
            return detail.isEmpty ? "Couldn't open the downloaded disk image."
                : "Couldn't open the downloaded disk image: \(detail)"
        case .appNotFound:
            return "The download doesn't contain the app."
        case .wrongBundleIdentifier(let found):
            return "The downloaded app is a different app (\(found ?? "no bundle identifier")), so it wasn't installed."
        case .notNewer(let found):
            return "The downloaded app (version \(found ?? "unknown")) isn't newer than this one, so it wasn't installed."
        case .invalidSignature:
            return "The downloaded app's code signature is broken, so it wasn't installed."
        case .noDownload:
            return "This release has no download the updater can install. Download it from the release page."
        }
    }
}

// MARK: - Check logic

enum UpdateCheck {

    /// `https://api.github.com/repos/<owner>/<repo>/releases/latest`, or nil
    /// if `repository` isn't an "owner/repo" slug.
    static func latestReleaseURL(repository: String) -> URL? {
        guard let (owner, name) = slugParts(repository) else { return nil }
        return URL(string: "https://api.github.com/repos/\(owner)/\(name)/releases/latest")
    }

    /// `https://github.com/<owner>/<repo>/releases`, for downloading by hand.
    static func releasesPageURL(repository: String) -> URL? {
        guard let (owner, name) = slugParts(repository) else { return nil }
        return URL(string: "https://github.com/\(owner)/\(name)/releases")
    }

    /// `<app name>/<version>`, e.g. `OpenSoundLink/1.2.0`: the User-Agent
    /// GitHub asks API clients to send. Nothing about the user or the Mac.
    /// Characters that don't belong in a product token become "-".
    static func userAgent(appName: String, version: String) -> String {
        func token(_ text: String, fallback: String) -> String {
            let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
            let cleaned = String(text.trimmingCharacters(in: .whitespacesAndNewlines)
                .map { allowed.contains($0) ? $0 : "-" })
            return cleaned.isEmpty ? fallback : cleaned
        }
        return "\(token(appName, fallback: "App"))/\(token(version, fallback: "0"))"
    }

    /// Maps a non-2xx API response to an error; nil for success.
    /// `headers` may use any capitalisation.
    static func failure(statusCode: Int, headers: [String: String], now: Date = Date()) -> UpdateCheckError? {
        if (200..<300).contains(statusCode) { return nil }
        var normalized: [String: String] = [:]
        for (key, value) in headers {
            normalized[key.lowercased()] = value.trimmingCharacters(in: .whitespaces)
        }
        if statusCode == 403 || statusCode == 429 {
            // Secondary rate limit: wait as long as Retry-After says.
            if let seconds = normalized["retry-after"].flatMap(Double.init) {
                return .rateLimited(retryAfterMinutes: minutes(seconds))
            }
            // Primary rate limit: the quota resets at X-RateLimit-Reset (epoch seconds).
            if normalized["x-ratelimit-remaining"] == "0" {
                let reset = normalized["x-ratelimit-reset"].flatMap(Double.init)
                return .rateLimited(retryAfterMinutes: reset.map { minutes($0 - now.timeIntervalSince1970) })
            }
            if statusCode == 429 { return .rateLimited(retryAfterMinutes: nil) }
        }
        if statusCode == 404 { return .noPublicReleases }
        return .httpStatus(statusCode)
    }

    /// Compares the latest release with the running version of the app
    /// called `appName` (its CFBundleName, which names the release's assets).
    /// A newer release with no usable disk image or zip is still offered,
    /// with no downloads, so its page can be opened instead.
    static func outcome(for release: GitHubRelease, currentVersion: String,
                        appName: String) throws -> UpdateCheckOutcome {
        // /releases/latest never returns these, but never offer one if it does.
        guard !release.draft, !release.prerelease else { return .upToDate }
        guard let latest = release.version else {
            throw UpdateCheckError.unrecognizedVersion(release.tagName)
        }
        guard let current = SemanticVersion(currentVersion) else {
            throw UpdateCheckError.unrecognizedVersion(currentVersion)
        }
        // A pre-release tag that wasn't marked as one only reaches beta users.
        if latest.isPreRelease && !current.isPreRelease { return .upToDate }
        guard latest > current else { return .upToDate }
        let name = release.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .available(AvailableUpdate(
            version: latest,
            tagName: release.tagName,
            title: name.isEmpty ? "Version \(latest)" : name,
            notesSummary: ReleaseNotes.plainSummary(release.body ?? ""),
            releasePageURL: release.htmlURL,
            publishedAt: release.publishedAt,
            downloads: release.updateDownloads(appName: appName)
        ))
    }

    /// Checks a downloaded app's Info.plist before it replaces the running
    /// one: the same bundle identifier and a newer CFBundleShortVersionString.
    /// Returns the downloaded version.
    static func validateDownloadedApp(info: [String: Any], bundleIdentifier: String,
                                      currentVersion: String) throws -> SemanticVersion {
        let identifier = info["CFBundleIdentifier"] as? String
        guard identifier == bundleIdentifier else {
            throw UpdateInstallError.wrongBundleIdentifier(identifier)
        }
        let versionText = info["CFBundleShortVersionString"] as? String
        guard let version = versionText.flatMap(SemanticVersion.init),
              let current = SemanticVersion(currentVersion), version > current else {
            throw UpdateInstallError.notNewer(versionText)
        }
        return version
    }

    /// macOS runs a quarantined app that hasn't been moved from a randomized,
    /// read-only path (App Translocation); such a copy can't replace itself.
    static func isTranslocated(path: String) -> Bool {
        path.contains("/AppTranslocation/")
    }

    private static func slugParts(_ repository: String) -> (Substring, Substring)? {
        let parts = repository.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy(isValidSlugComponent) else { return nil }
        return (parts[0], parts[1])
    }

    private static func isValidSlugComponent(_ component: Substring) -> Bool {
        guard !component.isEmpty, component.count <= 100, component != ".", component != ".." else { return false }
        return component.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                || byte == 0x2D || byte == 0x2E || byte == 0x5F   // - . _
        }
    }

    private static func minutes(_ seconds: Double) -> Int {
        max(1, Int((seconds / 60).rounded(.up)))
    }
}

// MARK: - Schedule

/// When automatic checks run.
enum UpdateSchedule {
    /// At most one automatic check a day.
    static let checkInterval: TimeInterval = 24 * 60 * 60
    /// The first check waits for launch (and Bluetooth) to settle.
    static let launchDelay: TimeInterval = 15
    /// How often to see whether a check is due.
    static let reevaluationInterval: TimeInterval = 4 * 60 * 60
    /// After the Mac wakes, give the network time to come back.
    static let wakeDelay: TimeInterval = 60

    /// True when no check got an answer in the last `checkInterval`, the
    /// clock was set back past the last check, or the last check found a
    /// version newer than the running one (so the offer survives a relaunch).
    static func isCheckDue(lastCheck: Date?, now: Date,
                           foundVersion: String? = nil, currentVersion: String? = nil) -> Bool {
        if let found = foundVersion.flatMap(SemanticVersion.init),
           let current = currentVersion.flatMap(SemanticVersion.init), found > current {
            return true
        }
        guard let lastCheck = lastCheck else { return true }
        return lastCheck > now || now.timeIntervalSince(lastCheck) >= checkInterval
    }
}

// MARK: - Release notes

enum ReleaseNotes {

    /// Sections left out of the summary: GitHub's credits, and the install
    /// steps the release workflow adds (the user has the app already).
    private static let skippedSections: Set<String> = ["new contributors", "install"]

    /// GitHub release notes reduced to short plain text for a settings view.
    ///
    /// Headings, emphasis, code spans and links keep only their text, list
    /// items start with "•", and HTML comments, the "New Contributors" and
    /// "Install" sections, the "by @user in <pull request>" credits and the
    /// "Full Changelog" line of generated notes are dropped. Text longer than
    /// `maxLength` is cut at a line or word break and ends in "…".
    static func plainSummary(_ markdown: String, maxLength: Int = 400) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let text = replacing(#"<!--[\s\S]*?-->"#, in: normalized, with: "")

        var lines: [String] = []
        var skippingSection = false
        for rawLine in text.components(separatedBy: "\n") {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                line = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                skippingSection = Self.skippedSections.contains(line.lowercased())
                if skippingSection { continue }
            } else if skippingSection {
                continue
            }
            let lowercased = line.lowercased()
            if lowercased.hasPrefix("**full changelog**") || lowercased.hasPrefix("full changelog:") { continue }

            if line.hasPrefix("* ") || line.hasPrefix("- ") || line.hasPrefix("+ ") {
                line = "• " + line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            }
            line = replacing(#"\[([^\]]+)\]\([^)]*\)"#, in: line, with: "$1")
            line = replacing(#"(\s+by\s+@[A-Za-z0-9-]+(\[bot\])?)?\s+in\s+https://github\.com/\S+/(pull|issues)/\d+\s*$"#,
                             in: line, with: "")
            line = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)

            if !line.isEmpty {
                lines.append(line)
            } else if let last = lines.last, !last.isEmpty {
                lines.append("")
            }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return truncated(lines.joined(separator: "\n"), maxLength: maxLength)
    }

    private static func truncated(_ text: String, maxLength: Int) -> String {
        guard maxLength > 0, text.count > maxLength else { return text }
        let prefix = String(text.prefix(maxLength))
        // End at a line break, else a space, unless that would drop over half.
        var cut = prefix[...]
        let minimumLength = maxLength / 2
        if let newline = prefix.lastIndex(of: "\n"),
           prefix.distance(from: prefix.startIndex, to: newline) >= minimumLength {
            cut = prefix[..<newline]
        } else if let space = prefix.lastIndex(of: " "),
                  prefix.distance(from: prefix.startIndex, to: space) >= minimumLength {
            cut = prefix[..<space]
        }
        while let last = cut.last, last.isWhitespace || ".,;:-•".contains(last) {
            cut = cut.dropLast()
        }
        return cut + "…"
    }

    private static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
