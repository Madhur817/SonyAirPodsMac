//
//  UpdateVersionTests.swift
//  OpenSoundLinkTests
//
//  The updater's pure logic (UpdateVersion.swift): version ordering, release
//  JSON decoding, asset selection, checksum files, GitHub API failures, the
//  update decision, downloaded-app validation, scheduling and release notes.
//

import XCTest
#if canImport(UpdateCore)
@testable import UpdateCore
#else
@testable import OpenSoundLink
#endif

/// The app's CFBundleName in these tests; the updater gets it from the bundle.
private let testAppName = "OpenSoundLink"

// MARK: - Versions

final class SemanticVersionTests: XCTestCase {

    func testParsesCommonForms() throws {
        XCTAssertEqual(SemanticVersion("v1.2.3"), SemanticVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(SemanticVersion("1.2")?.description, "1.2.0")
        XCTAssertEqual(SemanticVersion("V2")?.description, "2.0.0")
        XCTAssertEqual(SemanticVersion(" 1.2.3-beta.1\n")?.preRelease, ["beta", "1"])
        XCTAssertEqual(SemanticVersion("1.0.0-beta-2")?.preRelease, ["beta-2"])
        XCTAssertEqual(SemanticVersion("1.0.0+exp-sha.5114f85")?.buildMetadata, "exp-sha.5114f85")

        let full = try XCTUnwrap(SemanticVersion("1.2.3-rc.1+build.7"))
        XCTAssertEqual(full.preRelease, ["rc", "1"])
        XCTAssertEqual(full.buildMetadata, "build.7")
        XCTAssertEqual(full.description, "1.2.3-rc.1+build.7")
        XCTAssertTrue(full.isPreRelease)
        XCTAssertFalse(try XCTUnwrap(SemanticVersion("1.2.3")).isPreRelease)
    }

    func testRejectsMalformedVersions() {
        for text in ["", "v", "1.2.3.4", "1..2", "a.b.c", "1.2.x", "1.2.3-", "1.2.3-beta..1", "1.2.3+",
                     "-1.2.3", "1.2.3-be$ta", "１.２.３", "1.2.3 beta", "latest"] {
            XCTAssertNil(SemanticVersion(text), "\"\(text)\" shouldn't parse")
        }
    }

    func testOrderingFollowsSemVer() {
        // semver.org's precedence example, lowest first, plus multi-digit parts.
        let ascending = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
                         "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "1.1.0", "1.9.0", "1.10.0", "2.0.0"]
        let versions = ascending.compactMap(SemanticVersion.init)
        XCTAssertEqual(versions.count, ascending.count)
        for (lower, higher) in zip(versions, versions.dropFirst()) {
            XCTAssertLessThan(lower, higher)
            XCTAssertFalse(higher < lower, "\(higher) < \(lower)")
        }
        XCTAssertEqual(versions.reversed().sorted(), versions)
    }

    func testPreReleaseSortsBeforeItsRelease() throws {
        let beta = try XCTUnwrap(SemanticVersion("v1.2.3-beta.1"))
        XCTAssertLessThan(beta, try XCTUnwrap(SemanticVersion("1.2.3")))
        XCTAssertGreaterThan(beta, try XCTUnwrap(SemanticVersion("1.2.2")))
    }

    func testEqualityIgnoresPrefixMissingPartsAndBuildMetadata() {
        XCTAssertEqual(SemanticVersion("v1.2"), SemanticVersion("1.2.0"))
        XCTAssertEqual(SemanticVersion("1.2.0+42"), SemanticVersion("1.2.0+43"))
        XCTAssertEqual(SemanticVersion("1.0.0-beta.01"), SemanticVersion("1.0.0-beta.1"))
        XCTAssertNotEqual(SemanticVersion("1.0.0-beta"), SemanticVersion("1.0.0"))
        XCTAssertEqual(Set(["1.2", "1.2.0+x", "v1.2.0"].compactMap(SemanticVersion.init)).count, 1)
    }
}

// MARK: - Release JSON

final class GitHubReleaseTests: XCTestCase {

    /// A `GET /repos/{owner}/{repo}/releases/latest` response, as the release
    /// workflow would produce it (owner renamed).
    static let latestReleaseJSON = #"""
    {
      "url": "https://api.github.com/repos/example/OpenSoundLink/releases/267094401",
      "assets_url": "https://api.github.com/repos/example/OpenSoundLink/releases/267094401/assets",
      "upload_url": "https://uploads.github.com/repos/example/OpenSoundLink/releases/267094401/assets{?name,label}",
      "html_url": "https://github.com/example/OpenSoundLink/releases/tag/v1.2.0",
      "id": 267094401,
      "author": {
        "login": "github-actions[bot]",
        "id": 41898282,
        "node_id": "MDM6Qm90NDE4OTgyODI=",
        "avatar_url": "https://avatars.githubusercontent.com/in/15368?v=4",
        "html_url": "https://github.com/apps/github-actions",
        "type": "Bot",
        "user_view_type": "public",
        "site_admin": false
      },
      "node_id": "RE_kwDOOexample4D6v2B",
      "tag_name": "v1.2.0",
      "target_commitish": "main",
      "name": "OpenSoundLink 1.2.0",
      "draft": false,
      "immutable": false,
      "prerelease": false,
      "created_at": "2026-12-01T09:58:12Z",
      "updated_at": "2026-12-01T10:00:41Z",
      "published_at": "2026-12-01T10:00:40Z",
      "assets": [
        {
          "url": "https://api.github.com/repos/example/OpenSoundLink/releases/assets/301234567",
          "id": 301234567,
          "node_id": "RA_kwDOOexample4R9Wqh",
          "name": "OpenSoundLink-1.2.0.zip",
          "label": "",
          "uploader": { "login": "github-actions[bot]", "id": 41898282, "type": "Bot", "site_admin": false },
          "content_type": "application/zip",
          "state": "uploaded",
          "size": 2481152,
          "digest": "sha256:2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
          "download_count": 17,
          "created_at": "2026-12-01T10:00:20Z",
          "updated_at": "2026-12-01T10:00:22Z",
          "browser_download_url": "https://github.com/example/OpenSoundLink/releases/download/v1.2.0/OpenSoundLink-1.2.0.zip"
        },
        {
          "url": "https://api.github.com/repos/example/OpenSoundLink/releases/assets/301234568",
          "id": 301234568,
          "node_id": "RA_kwDOOexample4R9Wqi",
          "name": "OpenSoundLink-1.2.0.zip.sha256",
          "label": "",
          "uploader": { "login": "github-actions[bot]", "id": 41898282, "type": "Bot", "site_admin": false },
          "content_type": "application/octet-stream",
          "state": "uploaded",
          "size": 91,
          "digest": "sha256:5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03",
          "download_count": 15,
          "created_at": "2026-12-01T10:00:23Z",
          "updated_at": "2026-12-01T10:00:23Z",
          "browser_download_url": "https://github.com/example/OpenSoundLink/releases/download/v1.2.0/OpenSoundLink-1.2.0.zip.sha256"
        }
      ],
      "tarball_url": "https://api.github.com/repos/example/OpenSoundLink/tarball/v1.2.0",
      "zipball_url": "https://api.github.com/repos/example/OpenSoundLink/zipball/v1.2.0",
      "body": "## What's Changed\r\n* Save settings as scenes by @someone in https://github.com/example/OpenSoundLink/pull/12\r\n* Faster reconnect after sleep by @someone in https://github.com/example/OpenSoundLink/pull/14\r\n\r\n## New Contributors\r\n* @someone made their first contribution in https://github.com/example/OpenSoundLink/pull/12\r\n\r\n**Full Changelog**: https://github.com/example/OpenSoundLink/compare/v1.1.0...v1.2.0",
      "mentions_count": 1
    }
    """#

    static func sampleRelease() throws -> GitHubRelease {
        try GitHubRelease.decode(from: Data(latestReleaseJSON.utf8))
    }

    func testDecodesTheLatestReleaseResponse() throws {
        let release = try Self.sampleRelease()
        XCTAssertEqual(release.tagName, "v1.2.0")
        XCTAssertEqual(release.name, "OpenSoundLink 1.2.0")
        XCTAssertEqual(release.htmlURL.absoluteString, "https://github.com/example/OpenSoundLink/releases/tag/v1.2.0")
        XCTAssertFalse(release.draft)
        XCTAssertFalse(release.prerelease)
        XCTAssertEqual(release.publishedAt, Date(timeIntervalSince1970: 1_796_119_240))
        XCTAssertEqual(release.version, SemanticVersion(major: 1, minor: 2))
        XCTAssertEqual(release.body?.hasPrefix("## What's Changed\r\n* Save settings"), true)

        XCTAssertEqual(release.assets.map(\.name), ["OpenSoundLink-1.2.0.zip", "OpenSoundLink-1.2.0.zip.sha256"])
        let zip = release.assets[0]
        XCTAssertEqual(zip.size, 2_481_152)
        XCTAssertEqual(zip.browserDownloadURL.absoluteString,
                       "https://github.com/example/OpenSoundLink/releases/download/v1.2.0/OpenSoundLink-1.2.0.zip")
        XCTAssertEqual(zip.sha256, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        XCTAssertEqual(release.assets[1].size, 91)
    }

    func testDecodesNullsAndMissingFields() throws {
        let draft = try GitHubRelease.decode(from: Data(#"""
            {"tag_name": "v2.0.0", "name": null, "body": null, "draft": true, "prerelease": false,
             "html_url": "https://github.com/example/OpenSoundLink/releases/tag/untagged-1a2b3c",
             "published_at": null, "assets": []}
            """#.utf8))
        XCTAssertTrue(draft.draft)
        XCTAssertNil(draft.name)
        XCTAssertNil(draft.body)
        XCTAssertNil(draft.publishedAt)
        XCTAssertTrue(draft.assets.isEmpty)

        let minimal = try GitHubRelease.decode(from: Data(#"""
            {"tag_name": "v2.0.0", "html_url": "https://github.com/example/OpenSoundLink/releases/tag/v2.0.0",
             "assets": [{"name": "OpenSoundLink-2.0.0.zip", "size": 10,
                         "browser_download_url": "https://github.com/example/OpenSoundLink/releases/download/v2.0.0/OpenSoundLink-2.0.0.zip"}]}
            """#.utf8))
        XCTAssertFalse(minimal.draft)
        XCTAssertFalse(minimal.prerelease)
        XCTAssertNil(minimal.assets.first?.digest)
        XCTAssertNil(minimal.assets.first?.sha256)
    }

    func testToleratesOtherDateFormats() throws {
        func release(publishedAt: String) throws -> GitHubRelease {
            try GitHubRelease.decode(from: Data("""
                {"tag_name": "v1.0.0", "html_url": "https://github.com/example/OpenSoundLink/releases/tag/v1.0.0",
                 "published_at": "\(publishedAt)"}
                """.utf8))
        }
        let fractional = try XCTUnwrap(release(publishedAt: "2026-12-01T10:00:40.250Z").publishedAt)
        XCTAssertEqual(fractional.timeIntervalSince1970, 1_796_119_240.25, accuracy: 0.001)
        XCTAssertNil(try release(publishedAt: "yesterday").publishedAt)
    }

    func testRoundTripsThroughJSONEncoder() throws {
        let release = try Self.sampleRelease()
        XCTAssertEqual(try GitHubRelease.decode(from: JSONEncoder().encode(release)), release)
    }

    func testRejectsAnErrorBody() {
        let notFound = #"{"message": "Not Found", "documentation_url": "https://docs.github.com/rest", "status": "404"}"#
        XCTAssertThrowsError(try GitHubRelease.decode(from: Data(notFound.utf8)))
    }
}

// MARK: - Assets

final class AssetSelectionTests: XCTestCase {

    private func makeRelease(tag: String = "v1.2.0", assets names: [String]) -> GitHubRelease {
        let downloads = URL(string: "https://github.com/example/OpenSoundLink/releases/download")!
        return GitHubRelease(
            tagName: tag,
            htmlURL: URL(string: "https://github.com/example/OpenSoundLink/releases/tag/\(tag)")!,
            assets: names.map {
                GitHubRelease.Asset(name: $0, browserDownloadURL: downloads.appendingPathComponent(tag).appendingPathComponent($0), size: 1)
            }
        )
    }

    /// The archive the app called `appName` would download from a release with these assets.
    private func archiveName(tag: String = "v1.2.0", _ names: [String], appName: String = testAppName) -> String? {
        makeRelease(tag: tag, assets: names).appArchive(appName: appName)?.name
    }

    func testNamesAssetsLikeTheReleaseWorkflow() {
        XCTAssertEqual(ReleaseAssetNaming.archiveName(appName: "OpenSoundLink", version: "1.2.0"), "OpenSoundLink-1.2.0.zip")
        XCTAssertEqual(ReleaseAssetNaming.checksumName(archiveName: "OpenSoundLink-1.2.0.zip"), "OpenSoundLink-1.2.0.zip.sha256")
        XCTAssertEqual(ReleaseAssetNaming.diskImageName(appName: "OpenSoundLink", version: "1.2.0"), "OpenSoundLink-1.2.0.dmg")
    }

    func testTheZipChoiceIgnoresTheDiskImage() {
        let release = makeRelease(tag: "v1.2.0", assets: ["OpenSoundLink-1.2.0.dmg", "OpenSoundLink-1.2.0.dmg.sha256",
                                                          "OpenSoundLink-1.2.0.zip", "OpenSoundLink-1.2.0.zip.sha256"])
        let archive = release.appArchive(appName: testAppName)
        XCTAssertEqual(archive?.name, "OpenSoundLink-1.2.0.zip")
        XCTAssertEqual(archive.flatMap(release.checksumAsset(for:))?.name, "OpenSoundLink-1.2.0.zip.sha256")
        XCTAssertNil(archiveName(["OpenSoundLink-1.2.0.dmg", "OpenSoundLink-1.2.0.dmg.sha256"]))
    }

    // MARK: Disk image first

    /// The disk image the app called `appName` would download from a release with these assets.
    private func diskImageName(tag: String = "v1.2.0", _ names: [String], appName: String = testAppName) -> String? {
        makeRelease(tag: tag, assets: names).appDiskImage(appName: appName)?.name
    }

    func testPrefersTheDiskImageThenTheZip() {
        let release = makeRelease(tag: "v1.3.0", assets: ["OpenSoundLink-1.3.0.zip", "OpenSoundLink-1.3.0.zip.sha256",
                                                          "OpenSoundLink-1.3.0.dmg", "OpenSoundLink-1.3.0.dmg.sha256"])
        let downloads = release.updateDownloads(appName: testAppName)
        XCTAssertEqual(downloads.map(\.kind), [.diskImage, .zipArchive])
        XCTAssertEqual(downloads.map(\.asset.name), ["OpenSoundLink-1.3.0.dmg", "OpenSoundLink-1.3.0.zip"])
        XCTAssertEqual(downloads.map { $0.checksum?.name },
                       ["OpenSoundLink-1.3.0.dmg.sha256", "OpenSoundLink-1.3.0.zip.sha256"])
        XCTAssertEqual(downloads.map { $0.localFileName(appName: testAppName, version: SemanticVersion(major: 1, minor: 3)) },
                       ["OpenSoundLink-1.3.0.dmg", "OpenSoundLink-1.3.0.zip"])
    }

    func testOnlyOneFormLeavesOneDownload() {
        XCTAssertEqual(makeRelease(assets: ["OpenSoundLink-1.2.0.dmg", "OpenSoundLink-1.2.0.dmg.sha256"])
                        .updateDownloads(appName: testAppName).map(\.kind), [.diskImage])
        XCTAssertEqual(makeRelease(assets: ["OpenSoundLink-1.2.0.zip"]).updateDownloads(appName: testAppName).map(\.kind),
                       [.zipArchive])
        XCTAssertEqual(makeRelease(assets: ["Source.tar.gz", "OpenSoundLink-1.2.0.dmg.sha256"])
                        .updateDownloads(appName: testAppName), [])
    }

    func testChoosesTheDiskImageLikeTheZip() {
        XCTAssertEqual(diskImageName(["OpenSoundLink.dmg", "OpenSoundLink-1.2.0.dmg", "OpenSoundLink-1.2.0.zip"]),
                       "OpenSoundLink-1.2.0.dmg")
        XCTAssertEqual(diskImageName(tag: "v1.2", ["OpenSoundLink.dmg", "OpenSoundLink-1.2.0.dmg"]), "OpenSoundLink-1.2.0.dmg")
        XCTAssertEqual(diskImageName(tag: "1.2.0", ["opensoundlink-1.2.0.DMG"]), "opensoundlink-1.2.0.DMG")
        // After a rename the new name wins; a copy from before it takes the only image.
        XCTAssertEqual(diskImageName(["OpenSoundLink-1.2.0.dmg", "Earbuddy-1.2.0.dmg"], appName: "Earbuddy"),
                       "Earbuddy-1.2.0.dmg")
        XCTAssertEqual(diskImageName(["Earbuddy-1.2.0.dmg", "Earbuddy-1.2.0.zip"]), "Earbuddy-1.2.0.dmg")
        XCTAssertEqual(diskImageName(["Other.dmg", "OpenSoundLink-universal.dmg"]), "OpenSoundLink-universal.dmg")
        // Ambiguous, debug symbols, or missing: none.
        XCTAssertNil(diskImageName(["Tools.dmg", "Docs.dmg"]))
        XCTAssertNil(diskImageName(["OpenSoundLink-1.2.0-dSYMs.dmg", "OpenSoundLink-1.2.0.zip"]))
        XCTAssertNil(diskImageName(["OpenSoundLink-1.2.0.dmg.sha256"]))
    }

    func testFindsTheDiskImageChecksum() throws {
        func checksumName(_ names: [String]) throws -> String? {
            let release = makeRelease(assets: names)
            return release.checksumAsset(for: try XCTUnwrap(release.appDiskImage(appName: testAppName)))?.name
        }
        XCTAssertEqual(try checksumName(["OpenSoundLink-1.2.0.dmg", "OpenSoundLink-1.2.0.zip.sha256",
                                         "OpenSoundLink-1.2.0.dmg.sha256"]), "OpenSoundLink-1.2.0.dmg.sha256")
        XCTAssertEqual(try checksumName(["OpenSoundLink-1.2.0.dmg", "OpenSoundLink-1.2.0.sha256"]), "OpenSoundLink-1.2.0.sha256")
        XCTAssertEqual(try checksumName(["OpenSoundLink-1.2.0.dmg", "SHA256SUMS"]), "SHA256SUMS")
        // The zip's checksum never stands in for the image's.
        XCTAssertNil(try checksumName(["OpenSoundLink-1.2.0.dmg", "OpenSoundLink-1.2.0.zip.sha256"]))
    }

    func testDiskImageNeedsHTTPS() {
        let release = GitHubRelease(
            tagName: "v1.2.0",
            htmlURL: URL(string: "https://github.com/example/OpenSoundLink/releases/tag/v1.2.0")!,
            assets: [
                GitHubRelease.Asset(name: "OpenSoundLink-1.2.0.dmg",
                                    browserDownloadURL: URL(string: "http://example.com/OpenSoundLink-1.2.0.dmg")!, size: 1),
                GitHubRelease.Asset(name: "OpenSoundLink-1.2.0.zip",
                                    browserDownloadURL: URL(string: "https://example.com/OpenSoundLink-1.2.0.zip")!, size: 1),
            ]
        )
        XCTAssertNil(release.appDiskImage(appName: testAppName))
        XCTAssertEqual(release.updateDownloads(appName: testAppName).map(\.asset.name), ["OpenSoundLink-1.2.0.zip"])
    }

    func testPrefersTheVersionedZip() {
        XCTAssertEqual(archiveName(["OpenSoundLink.zip", "OpenSoundLink-1.2.0-dSYMs.zip",
                                    "OpenSoundLink-1.2.0.zip", "OpenSoundLink-1.2.0.zip.sha256"]),
                       "OpenSoundLink-1.2.0.zip")
    }

    func testMatchesTheTagAsWrittenOrNormalized() {
        XCTAssertEqual(archiveName(tag: "v1.2", ["OpenSoundLink.zip", "OpenSoundLink-1.2.zip"]), "OpenSoundLink-1.2.zip")
        XCTAssertEqual(archiveName(tag: "v1.2", ["OpenSoundLink.zip", "OpenSoundLink-1.2.0.zip"]), "OpenSoundLink-1.2.0.zip")
        XCTAssertEqual(archiveName(tag: "1.2.0", ["sonyairpodsmac-1.2.0.ZIP"]), "sonyairpodsmac-1.2.0.ZIP")
    }

    func testFollowsTheAppName() {
        // After a rename, the new name's archive wins over a leftover old one.
        XCTAssertEqual(archiveName(["OpenSoundLink-1.2.0.zip", "Earbuddy-1.2.0.zip"], appName: "Earbuddy"), "Earbuddy-1.2.0.zip")
        // A copy from before the rename still finds the release's only zip.
        XCTAssertEqual(archiveName(["Earbuddy-1.2.0.zip", "Earbuddy-1.2.0.zip.sha256"], appName: "OpenSoundLink"),
                       "Earbuddy-1.2.0.zip")
    }

    func testFallsBackToAnotherAppZip() {
        XCTAssertEqual(archiveName(["Source.zip", "OpenSoundLink-universal.zip", "OpenSoundLink.dmg"]),
                       "OpenSoundLink-universal.zip")
        XCTAssertEqual(archiveName(["OpenSoundLink-macOS.zip", "OpenSoundLink-1.2.0-macOS.zip"]),
                       "OpenSoundLink-1.2.0-macOS.zip")
    }

    func testFindsNoArchiveWhenItIsAmbiguousOrMissing() {
        XCTAssertNil(archiveName(["Source.zip", "Docs.zip", "OpenSoundLink-1.2.0-dSYMs.zip"]))
        XCTAssertNil(archiveName(["OpenSoundLink-1.2.0-dSYMs.zip", "OpenSoundLink-1.2.0.dmg", "OpenSoundLink-1.2.0.zip.sha256"]))
        XCTAssertNil(archiveName([]))
    }

    func testFindsTheChecksumAsset() throws {
        func checksumName(_ names: [String]) throws -> String? {
            let release = makeRelease(assets: names)
            return release.checksumAsset(for: try XCTUnwrap(release.appArchive(appName: testAppName)))?.name
        }
        XCTAssertEqual(try checksumName(["SHA256SUMS", "OpenSoundLink-1.2.0.zip", "OpenSoundLink-1.2.0.zip.sha256"]),
                       "OpenSoundLink-1.2.0.zip.sha256")
        XCTAssertEqual(try checksumName(["OpenSoundLink-1.2.0.zip", "OpenSoundLink-1.2.0.SHA256"]), "OpenSoundLink-1.2.0.SHA256")
        XCTAssertEqual(try checksumName(["OpenSoundLink-1.2.0.zip", "SHA256SUMS"]), "SHA256SUMS")
        XCTAssertNil(try checksumName(["OpenSoundLink-1.2.0.zip", "OpenSoundLink-1.1.0.zip.sha256"]))
    }

    func testIgnoresAssetsNotServedOverHTTPS() {
        let release = GitHubRelease(
            tagName: "v1.2.0",
            htmlURL: URL(string: "https://github.com/example/OpenSoundLink/releases/tag/v1.2.0")!,
            assets: [
                GitHubRelease.Asset(name: "OpenSoundLink-1.2.0.zip",
                                    browserDownloadURL: URL(string: "http://example.com/OpenSoundLink-1.2.0.zip")!, size: 1),
                GitHubRelease.Asset(name: "OpenSoundLink-1.2.0.zip.sha256",
                                    browserDownloadURL: URL(fileURLWithPath: "/tmp/OpenSoundLink-1.2.0.zip.sha256"), size: 1),
            ]
        )
        XCTAssertNil(release.appArchive(appName: testAppName))
        let archive = GitHubRelease.Asset(name: "OpenSoundLink-1.2.0.zip",
                                          browserDownloadURL: URL(string: "https://github.com/example/a.zip")!, size: 1)
        XCTAssertNil(release.checksumAsset(for: archive))
    }
}

// MARK: - Checksums

final class ChecksumTests: XCTestCase {

    private let digest = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
    private let zip = "OpenSoundLink-1.2.0.zip"

    func testReadsShasumOutput() {
        // `shasum -a 256 <zip> > <zip>.sha256`, as the release workflow writes it.
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: "\(digest)  \(zip)\n", for: zip), digest)
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: "\(digest) *\(zip)", for: zip), digest)
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: "\(digest.uppercased())  dist/\(zip)\r\n", for: zip), digest)
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: "\(digest)\n", for: zip), digest)
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: "# built by CI\n\n\(digest)  \(zip)\n", for: zip), digest)
    }

    func testReadsBSDStyleLines() {
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: "SHA256 (\(zip)) = \(digest)\n", for: zip), digest)
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: "SHA2-256(\(zip))= \(digest)", for: zip), digest)
    }

    func testPicksTheMatchingEntryAmongSeveral() {
        let other = String(repeating: "a", count: 64)
        let text = "\(other)  OpenSoundLink-1.2.0-dSYMs.zip\n\(digest)  ./\(zip)\n"
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: text, for: zip), digest)
        XCTAssertNil(SHA256Checksum.expectedDigest(in: text, for: "OpenSoundLink-9.9.9.zip"))
    }

    func testUsesASingleEntryWhateverItsName() {
        XCTAssertEqual(SHA256Checksum.expectedDigest(in: "\(digest)  OpenSoundLink.zip\n", for: zip), digest)
    }

    func testRejectsFilesWithoutAValidDigest() {
        let texts = ["", "\n\n", "# nothing here", "\(digest.dropLast())  \(zip)", "\(digest)z  \(zip)",
                     "not a checksum", "SHA256 (\(zip)) = 1234", "<html><body>Not Found</body></html>"]
        for text in texts {
            XCTAssertNil(SHA256Checksum.expectedDigest(in: text, for: zip), text)
        }
    }

    func testValidatesHexDigests() {
        XCTAssertTrue(SHA256Checksum.isHexDigest(digest))
        XCTAssertTrue(SHA256Checksum.isHexDigest(digest.uppercased()))
        XCTAssertFalse(SHA256Checksum.isHexDigest(String(digest.dropLast())))
        XCTAssertFalse(SHA256Checksum.isHexDigest(digest.dropLast() + "g"))
    }

    func testReadsTheDigestGitHubComputes() {
        let url = URL(string: "https://github.com/example/OpenSoundLink/releases/download/v1.2.0/OpenSoundLink-1.2.0.zip")!
        func asset(digest: String?) -> GitHubRelease.Asset {
            GitHubRelease.Asset(name: zip, browserDownloadURL: url, size: 1, digest: digest)
        }
        XCTAssertEqual(asset(digest: "sha256:\(digest.uppercased())").sha256, digest)
        XCTAssertNil(asset(digest: "sha512:\(digest)").sha256)
        XCTAssertNil(asset(digest: "sha256:1234").sha256)
        XCTAssertNil(asset(digest: nil).sha256)
    }
}

// MARK: - GitHub API

final class UpdateCheckTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_796_119_240)

    func testBuildsURLsFromTheRepositorySlug() {
        XCTAssertEqual(UpdateCheck.latestReleaseURL(repository: "example/OpenSoundLink")?.absoluteString,
                       "https://api.github.com/repos/example/OpenSoundLink/releases/latest")
        XCTAssertEqual(UpdateCheck.releasesPageURL(repository: " example/Open.Sound_Link-2 ")?.absoluteString,
                       "https://github.com/example/Open.Sound_Link-2/releases")
        for slug in ["", "example", "example/", "/OpenSoundLink", "a/b/c", "example/repo?per_page=1",
                     "example/re po", "../OpenSoundLink", "example/..", "exämple/repo"] {
            XCTAssertNil(UpdateCheck.latestReleaseURL(repository: slug), slug)
        }
    }

    func testUserAgentIsJustTheAppAndVersion() {
        XCTAssertEqual(UpdateCheck.userAgent(appName: "OpenSoundLink", version: "1.2.0"), "OpenSoundLink/1.2.0")
        XCTAssertEqual(UpdateCheck.userAgent(appName: "Open Sound Link", version: "1.3.0-beta.1"),
                       "Open-Sound-Link/1.3.0-beta.1")
        XCTAssertEqual(UpdateCheck.userAgent(appName: " Café ", version: ""), "Caf-/0")
        XCTAssertEqual(UpdateCheck.userAgent(appName: "", version: "2.0"), "App/2.0")
    }

    func testSuccessIsNotAFailure() {
        XCTAssertNil(UpdateCheck.failure(statusCode: 200, headers: [:], now: now))
    }

    func testNotFoundMeansNoPublicReleases() {
        // GitHub answers 404 both when there's no release and when the repository is private.
        let failure = UpdateCheck.failure(statusCode: 404, headers: [:], now: now)
        XCTAssertEqual(failure, .noPublicReleases)
        XCTAssertEqual(failure?.errorDescription?.hasPrefix("No public releases found"), true)
    }

    func testPrimaryRateLimitWaitsForTheReset() {
        let reset = Int(now.timeIntervalSince1970)
        let headers = ["X-RateLimit-Limit": "60", "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(reset + 125)"]
        let failure = UpdateCheck.failure(statusCode: 403, headers: headers, now: now)
        XCTAssertEqual(failure, .rateLimited(retryAfterMinutes: 3))
        XCTAssertEqual(failure?.errorDescription, "GitHub's rate limit was reached. Try again in 3 minutes.")

        let pastReset = ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "\(reset - 5)"]
        XCTAssertEqual(UpdateCheck.failure(statusCode: 429, headers: pastReset, now: now), .rateLimited(retryAfterMinutes: 1))
        XCTAssertEqual(UpdateCheck.failure(statusCode: 403, headers: ["X-RateLimit-Remaining": "0"], now: now),
                       .rateLimited(retryAfterMinutes: nil))
    }

    func testSecondaryRateLimitUsesRetryAfter() {
        XCTAssertEqual(UpdateCheck.failure(statusCode: 403, headers: ["Retry-After": "30"], now: now),
                       .rateLimited(retryAfterMinutes: 1))
        XCTAssertEqual(UpdateCheck.failure(statusCode: 429, headers: ["retry-after": "600"], now: now),
                       .rateLimited(retryAfterMinutes: 10))
        XCTAssertEqual(UpdateCheck.failure(statusCode: 429, headers: [:], now: now), .rateLimited(retryAfterMinutes: nil))
        XCTAssertEqual(UpdateCheckError.rateLimited(retryAfterMinutes: 1).errorDescription,
                       "GitHub's rate limit was reached. Try again in 1 minute.")
        XCTAssertEqual(UpdateCheckError.rateLimited(retryAfterMinutes: nil).errorDescription,
                       "GitHub's rate limit was reached. Try again later.")
    }

    func testOtherStatusesAreReported() {
        XCTAssertEqual(UpdateCheck.failure(statusCode: 403, headers: ["X-RateLimit-Remaining": "59"], now: now),
                       .httpStatus(403))
        let outage = UpdateCheck.failure(statusCode: 503, headers: [:], now: now)
        XCTAssertEqual(outage, .httpStatus(503))
        XCTAssertEqual(outage?.errorDescription?.contains("Try again later"), true)
    }
}

// MARK: - Update decision

final class UpdateDecisionTests: XCTestCase {

    private func makeRelease(tag: String = "v1.2.0", name: String? = "OpenSoundLink 1.2.0", body: String? = nil,
                             draft: Bool = false, prerelease: Bool = false,
                             assets names: [String] = ["OpenSoundLink-1.2.0.zip", "OpenSoundLink-1.2.0.zip.sha256"]) -> GitHubRelease {
        let downloads = URL(string: "https://github.com/example/OpenSoundLink/releases/download")!
        return GitHubRelease(
            tagName: tag, name: name, body: body,
            htmlURL: URL(string: "https://github.com/example/OpenSoundLink/releases/tag/\(tag)")!,
            draft: draft, prerelease: prerelease,
            assets: names.map {
                GitHubRelease.Asset(name: $0, browserDownloadURL: downloads.appendingPathComponent(tag).appendingPathComponent($0), size: 1)
            }
        )
    }

    private func outcome(_ release: GitHubRelease, current: String) throws -> UpdateCheckOutcome {
        try UpdateCheck.outcome(for: release, currentVersion: current, appName: testAppName)
    }

    func testOffersANewerRelease() throws {
        let body = "## What's Changed\n* Faster reconnect by @someone in https://github.com/example/OpenSoundLink/pull/14"
        let result = try outcome(makeRelease(body: body), current: "1.0.0")
        guard case .available(let update) = result else { return XCTFail("expected an update, got \(result)") }
        XCTAssertEqual(update.version, SemanticVersion(major: 1, minor: 2))
        XCTAssertEqual(update.tagName, "v1.2.0")
        XCTAssertEqual(update.title, "OpenSoundLink 1.2.0")
        XCTAssertEqual(update.notesSummary, "What's Changed\n• Faster reconnect")
        XCTAssertEqual(update.downloads.map(\.asset.name), ["OpenSoundLink-1.2.0.zip"])
        XCTAssertEqual(update.downloads.first?.checksum?.name, "OpenSoundLink-1.2.0.zip.sha256")
        XCTAssertTrue(update.canInstall)
        XCTAssertEqual(update.releasePageURL.absoluteString, "https://github.com/example/OpenSoundLink/releases/tag/v1.2.0")
    }

    func testOffersTheDecodedSampleTo1_0_0() throws {
        let result = try outcome(GitHubReleaseTests.sampleRelease(), current: "1.0.0")
        guard case .available(let update) = result else { return XCTFail("expected an update, got \(result)") }
        let zip = try XCTUnwrap(update.downloads.first { $0.kind == .zipArchive })
        XCTAssertEqual(zip.asset.sha256, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        XCTAssertEqual(zip.checksum?.name, "OpenSoundLink-1.2.0.zip.sha256")
        XCTAssertEqual(update.publishedAt, Date(timeIntervalSince1970: 1_796_119_240))
        XCTAssertEqual(update.notesSummary, "What's Changed\n• Save settings as scenes\n• Faster reconnect after sleep")
    }

    func testSameOrOlderReleaseIsUpToDate() throws {
        XCTAssertEqual(try outcome(makeRelease(), current: "1.2.0"), .upToDate)
        XCTAssertEqual(try outcome(makeRelease(), current: "1.2"), .upToDate)
        XCTAssertEqual(try outcome(makeRelease(), current: "1.10.0"), .upToDate)
    }

    func testSkipsDraftsAndPreReleases() throws {
        XCTAssertEqual(try outcome(makeRelease(draft: true), current: "1.0.0"), .upToDate)
        XCTAssertEqual(try outcome(makeRelease(prerelease: true), current: "1.0.0"), .upToDate)

        // A pre-release tag that wasn't marked as one only reaches beta users.
        let beta = makeRelease(tag: "v1.3.0-beta.1", assets: ["OpenSoundLink-1.3.0-beta.1.zip"])
        XCTAssertEqual(try outcome(beta, current: "1.2.0"), .upToDate)
        guard case .available(let update) = try outcome(beta, current: "1.3.0-alpha.2") else {
            return XCTFail("a beta user should get the next beta")
        }
        XCTAssertEqual(update.downloads.map(\.asset.name), ["OpenSoundLink-1.3.0-beta.1.zip"])
    }

    func testBetaUserGetsTheFinalRelease() throws {
        guard case .available(let update) = try outcome(makeRelease(), current: "1.2.0-beta.3") else {
            return XCTFail("1.2.0 is newer than 1.2.0-beta.3")
        }
        XCTAssertEqual(update.version.description, "1.2.0")
    }

    func testUntitledReleaseIsNamedAfterItsVersion() throws {
        for name in [nil, "", "  "] as [String?] {
            guard case .available(let update) = try outcome(makeRelease(name: name), current: "1.0.0") else {
                return XCTFail("expected an update")
            }
            XCTAssertEqual(update.title, "Version 1.2.0")
            XCTAssertEqual(update.notesSummary, "")
        }
    }

    func testUnusableReleasesThrow() {
        XCTAssertThrowsError(try outcome(makeRelease(tag: "latest"), current: "1.0.0")) {
            XCTAssertEqual($0 as? UpdateCheckError, .unrecognizedVersion("latest"))
        }
        XCTAssertThrowsError(try outcome(makeRelease(), current: "dev")) {
            XCTAssertEqual($0 as? UpdateCheckError, .unrecognizedVersion("dev"))
        }
    }

    func testOffersTheDiskImageFirst() throws {
        let release = makeRelease(tag: "v1.3.0", assets: ["OpenSoundLink-1.3.0.dmg", "OpenSoundLink-1.3.0.dmg.sha256",
                                                          "OpenSoundLink-1.3.0.zip", "OpenSoundLink-1.3.0.zip.sha256"])
        guard case .available(let update) = try outcome(release, current: "1.2.0") else { return XCTFail("expected an update") }
        XCTAssertEqual(update.downloads.map(\.kind), [.diskImage, .zipArchive])
    }

    func testNewerReleaseWithoutADownloadOffersItsPage() throws {
        // Neither a usable disk image nor a zip: offered with no downloads, so
        // the settings show Download… (the release page) instead of an error.
        for assets in [["Source.tar.gz"], [], ["OpenSoundLink-1.2.0.dmg.sha256"]] {
            guard case .available(let update) = try outcome(makeRelease(assets: assets), current: "1.0.0") else {
                return XCTFail("expected an update for \(assets)")
            }
            XCTAssertFalse(update.canInstall)
            XCTAssertEqual(update.downloads, [])
            XCTAssertEqual(update.releasePageURL.absoluteString, "https://github.com/example/OpenSoundLink/releases/tag/v1.2.0")
        }
        // Still nothing to offer when it isn't newer.
        XCTAssertEqual(try outcome(makeRelease(assets: []), current: "1.2.0"), .upToDate)
    }
}

// MARK: - Which download to try

final class UpdateInstallPlanTests: XCTestCase {

    private func download(_ kind: UpdatePackageKind) -> UpdateDownload {
        let name = kind.assetName(appName: testAppName, version: "1.3.0")
        return UpdateDownload(
            kind: kind,
            asset: GitHubRelease.Asset(name: name, browserDownloadURL: URL(string: "https://example.com/\(name)")!, size: 1),
            checksum: nil)
    }

    func testTriesTheDiskImageThenFallsBackToTheZip() {
        let dmg = download(.diskImage), zip = download(.zipArchive)
        XCTAssertEqual(UpdateInstallPlan.nextDownload(in: [dmg, zip], after: []), dmg)
        XCTAssertEqual(UpdateInstallPlan.nextDownload(in: [dmg, zip], after: [dmg]), zip)
        XCTAssertNil(UpdateInstallPlan.nextDownload(in: [dmg, zip], after: [dmg, zip]))
        // A release with only one form has no fallback.
        XCTAssertNil(UpdateInstallPlan.nextDownload(in: [dmg], after: [dmg]))
        XCTAssertNil(UpdateInstallPlan.nextDownload(in: [], after: []))
    }

    func testReportsTheLastFailure() {
        let dmg = download(.diskImage), zip = download(.zipArchive)
        let both: [(UpdateDownload, Error)] = [(dmg, UpdateInstallError.diskImageFailed("hdiutil timed out")),
                                               (zip, UpdateInstallError.checksumMismatch)]
        XCTAssertEqual(UpdateInstallPlan.errorToReport(both) as? UpdateInstallError, .checksumMismatch)
        XCTAssertEqual(UpdateInstallPlan.errorToReport(Array(both.prefix(1))) as? UpdateInstallError,
                       .diskImageFailed("hdiutil timed out"))
        XCTAssertEqual(UpdateInstallPlan.errorToReport([]) as? UpdateInstallError, .noDownload)
    }

    func testDiskImageErrorsReadWell() {
        XCTAssertEqual(UpdateInstallError.diskImageFailed("").errorDescription, "Couldn't open the downloaded disk image.")
        XCTAssertEqual(UpdateInstallError.diskImageFailed("hdiutil timed out").errorDescription,
                       "Couldn't open the downloaded disk image: hdiutil timed out")
        XCTAssertNotNil(UpdateInstallError.noDownload.errorDescription)
        XCTAssertEqual(UpdatePackageKind.preferenceOrder, [.diskImage, .zipArchive])
        XCTAssertEqual(UpdatePackageKind.diskImage.assetName(appName: "A", version: "1.0.0"), "A-1.0.0.dmg")
    }
}

// MARK: - Installing

final class DownloadedAppValidationTests: XCTestCase {

    private let bundleID = "com.example.OpenSoundLink"

    func testAcceptsTheSameAppWithANewerVersion() throws {
        let info: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "57"]
        let version = try UpdateCheck.validateDownloadedApp(info: info, bundleIdentifier: bundleID, currentVersion: "1.0.0")
        XCTAssertEqual(version, SemanticVersion(major: 1, minor: 2))
    }

    func testRejectsADifferentApp() {
        let other: [String: Any] = ["CFBundleIdentifier": "com.example.Other", "CFBundleShortVersionString": "9.0.0"]
        XCTAssertThrowsError(try UpdateCheck.validateDownloadedApp(info: other, bundleIdentifier: bundleID, currentVersion: "1.0.0")) {
            XCTAssertEqual($0 as? UpdateInstallError, .wrongBundleIdentifier("com.example.Other"))
        }
        XCTAssertThrowsError(try UpdateCheck.validateDownloadedApp(info: ["CFBundleShortVersionString": "9.0.0"],
                                                                   bundleIdentifier: bundleID, currentVersion: "1.0.0")) {
            XCTAssertEqual($0 as? UpdateInstallError, .wrongBundleIdentifier(nil))
        }
    }

    func testRejectsAVersionThatIsNotNewer() {
        for version in ["1.0.0", "0.9.9", "1.0.0-beta.1", "garbage"] {
            let info: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version]
            XCTAssertThrowsError(try UpdateCheck.validateDownloadedApp(info: info, bundleIdentifier: bundleID, currentVersion: "1.0.0")) {
                XCTAssertEqual($0 as? UpdateInstallError, .notNewer(version))
            }
        }
        XCTAssertThrowsError(try UpdateCheck.validateDownloadedApp(info: ["CFBundleIdentifier": bundleID],
                                                                   bundleIdentifier: bundleID, currentVersion: "1.0.0")) {
            XCTAssertEqual($0 as? UpdateInstallError, .notNewer(nil))
        }
    }

    func testDetectsAppTranslocation() {
        XCTAssertTrue(UpdateCheck.isTranslocated(
            path: "/private/var/folders/q1/x7k2/T/AppTranslocation/0A1B2C3D-1111-2222-3333-444455556666/d/OpenSoundLink.app"))
        XCTAssertFalse(UpdateCheck.isTranslocated(path: "/Applications/OpenSoundLink.app"))
    }
}

// MARK: - Schedule and phases

final class UpdateScheduleTests: XCTestCase {

    func testChecksAtMostOnceADay() {
        let now = Date(timeIntervalSince1970: 1_796_119_240)
        XCTAssertTrue(UpdateSchedule.isCheckDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdateSchedule.isCheckDue(lastCheck: now.addingTimeInterval(-23 * 3600), now: now))
        XCTAssertTrue(UpdateSchedule.isCheckDue(lastCheck: now.addingTimeInterval(-24 * 3600), now: now))
        XCTAssertTrue(UpdateSchedule.isCheckDue(lastCheck: now.addingTimeInterval(3600), now: now), "clock set back")
        XCTAssertLessThan(UpdateSchedule.reevaluationInterval, UpdateSchedule.checkInterval)
    }

    func testAFoundUpdateIsCheckedAgainAfterARelaunch() {
        let now = Date(timeIntervalSince1970: 1_796_119_240)
        let recently = now.addingTimeInterval(-3600)
        XCTAssertTrue(UpdateSchedule.isCheckDue(lastCheck: recently, now: now, foundVersion: "1.2.0", currentVersion: "1.0.0"))
        // Installed since, or nothing usable stored: back to once a day.
        XCTAssertFalse(UpdateSchedule.isCheckDue(lastCheck: recently, now: now, foundVersion: "1.2.0", currentVersion: "1.2.0"))
        XCTAssertFalse(UpdateSchedule.isCheckDue(lastCheck: recently, now: now, foundVersion: "garbage", currentVersion: "1.0.0"))
        XCTAssertFalse(UpdateSchedule.isCheckDue(lastCheck: recently, now: now, foundVersion: nil, currentVersion: "1.0.0"))
    }

    func testBusyPhasesBlockNewWork() throws {
        guard case .available(let update) = try UpdateCheck.outcome(for: GitHubReleaseTests.sampleRelease(),
                                                                     currentVersion: "1.0.0", appName: testAppName) else {
            return XCTFail("expected an update")
        }
        XCTAssertTrue(UpdatePhase.checking.isBusy)
        XCTAssertTrue(UpdatePhase.downloading(0.5).isBusy)
        XCTAssertTrue(UpdatePhase.installing.isBusy)
        for phase in [UpdatePhase.idle, .upToDate, .available(update), .failed("offline")] {
            XCTAssertFalse(phase.isBusy, "\(phase)")
        }
    }
}

// MARK: - Release notes

final class ReleaseNotesTests: XCTestCase {

    func testCleansUpGeneratedNotes() throws {
        let body = try XCTUnwrap(GitHubReleaseTests.sampleRelease().body)
        XCTAssertEqual(ReleaseNotes.plainSummary(body),
                       "What's Changed\n• Save settings as scenes\n• Faster reconnect after sleep")
        XCTAssertEqual(ReleaseNotes.plainSummary("* Bump actions by @dependabot[bot] in https://github.com/example/OpenSoundLink/pull/9"),
                       "• Bump actions")
    }

    func testSkipsTheInstallSection() {
        // The release workflow appends install steps after the generated notes.
        let body = """
            ## What's Changed
            * Faster reconnect by @someone in https://github.com/example/OpenSoundLink/pull/14

            **Full Changelog**: https://github.com/example/OpenSoundLink/compare/v1.1.0...v1.2.0

            ## Install

            **Download `OpenSoundLink-1.2.0.dmg`**, open it and drag OpenSoundLink onto Applications.
            """
        XCTAssertEqual(ReleaseNotes.plainSummary(body), "What's Changed\n• Faster reconnect")
    }

    func testKeepsHandWrittenNotesReadable() {
        let body = """
            <!-- Release notes template -->
            ### Fixes

            - **Faster** connection to the [WF-C510](https://example.com/wf-c510)
            - Fixed `Copy Diagnostics`



            Thanks for testing!
            """
        XCTAssertEqual(ReleaseNotes.plainSummary(body),
                       "Fixes\n\n• Faster connection to the WF-C510\n• Fixed Copy Diagnostics\n\nThanks for testing!")
        XCTAssertEqual(ReleaseNotes.plainSummary(""), "")
        XCTAssertEqual(ReleaseNotes.plainSummary(" \r\n \n"), "")
    }

    func testTruncatesAtALineBreak() {
        let body = (1...40).map { "* Fix number \($0)" }.joined(separator: "\n")
        XCTAssertEqual(ReleaseNotes.plainSummary(body, maxLength: 60),
                       "• Fix number 1\n• Fix number 2\n• Fix number 3\n• Fix number 4…")
    }

    func testTruncatesAtAWordBreak() {
        let body = String(repeating: "Improved connection reliability. ", count: 30)
        let summary = ReleaseNotes.plainSummary(body, maxLength: 100)
        XCTAssertLessThanOrEqual(summary.count, 101)
        XCTAssertTrue(summary.hasSuffix("reliability…"), summary)
        XCTAssertTrue(body.hasPrefix(String(summary.dropLast())))
    }
}
