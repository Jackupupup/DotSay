import Foundation
import Testing
@testable import DotSayCore

@Suite("UpdateCheckerAndMetadata")
struct UpdateCheckerTests {
    @Test func semanticVersionParsesAndComparesCorrectly() {
        #expect(SemanticVersion("v0.1.2") == SemanticVersion("0.1.2"))
        #expect(SemanticVersion("V1.2") == SemanticVersion("1.2.0"))
        #expect(SemanticVersion("0.1.2+build.9") == SemanticVersion("0.1.2"))
        #expect(SemanticVersion("0.1.2")! < SemanticVersion("0.1.3")!)
        #expect(SemanticVersion("0.1.9")! < SemanticVersion("0.1.10")!)
        #expect(SemanticVersion("0.1.3-beta.1")! < SemanticVersion("0.1.3")!)
        #expect(SemanticVersion("0.1.3-alpha.1")! < SemanticVersion("0.1.3-beta.1")!)
        #expect(SemanticVersion("0.1.3-beta.2")! < SemanticVersion("0.1.3-beta.10")!)
        #expect(SemanticVersion("0.2.0")! > SemanticVersion("0.1.99")!)

        #expect(SemanticVersion("") == nil)
        #expect(SemanticVersion("v") == nil)
        #expect(SemanticVersion("1") == nil)
        #expect(SemanticVersion("1.2.3.4") == nil)
        #expect(SemanticVersion("0.1.x") == nil)
        #expect(SemanticVersion("0.1.2-") == nil)
    }

    @Test func trustedReleaseURLValidatorBlocksUntrustedHostsAndSchemes() {
        let validRelease = URL(string: "https://github.com/Jackupupup/DotSay/releases/tag/v0.1.3")!
        let validDownload = URL(string: "https://github.com/Jackupupup/DotSay/releases/download/v0.1.3/DotSay-0.1.3-macOS-Universal.dmg")!
        let httpDowngrade = URL(string: "http://github.com/Jackupupup/DotSay/releases/tag/v0.1.3")!
        let otherRepo = URL(string: "https://github.com/someone-else/DotSay/releases/tag/v0.1.3")!
        let spoofedHost = URL(string: "https://evil.example.com/Jackupupup/DotSay/releases/tag/v0.1.3")!

        #expect(UpdateChecker.isTrustedReleaseURL(validRelease) == true)
        #expect(UpdateChecker.isTrustedReleaseURL(validDownload) == true)
        #expect(UpdateChecker.isTrustedReleaseURL(httpDowngrade) == false)
        #expect(UpdateChecker.isTrustedReleaseURL(otherRepo) == false)
        #expect(UpdateChecker.isTrustedReleaseURL(spoofedHost) == false)
    }

    @Test func parseLatestReleaseDetectsNewVersionSelectsDMGAndCleansNotes() throws {
        let json = """
        {
          "tag_name": "v0.1.3",
          "name": "DotSay v0.1.3",
          "html_url": "https://github.com/Jackupupup/DotSay/releases/tag/v0.1.3",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-22T08:00:00Z",
          "body": "## DotSay v0.1.3\\n\\n新增关于页与版本检查更新。\\n\\n### 更新内容\\n- **显示应用图标与版本号**：支持一键复制版本信息。\\n- **新增检查更新**：自动或手动检查 GitHub Releases。\\n\\n---\\n\\n### 首次打开说明\\n运行 xattr -cr /Applications/DotSay.app\\n\\n---\\n\\n<details>\\n<summary>English Release Notes</summary>\\nEnglish text here\\n</details>",
          "assets": [
            {
              "name": "checksums.txt",
              "size": 128,
              "browser_download_url": "https://github.com/Jackupupup/DotSay/releases/download/v0.1.3/checksums.txt"
            },
            {
              "name": "DotSay-0.1.3-macOS-Universal.dmg",
              "size": 3100000,
              "browser_download_url": "https://github.com/Jackupupup/DotSay/releases/download/v0.1.3/DotSay-0.1.3-macOS-Universal.dmg"
            }
          ]
        }
        """

        let eval = try UpdateChecker.parseLatestRelease(data: Data(json.utf8), currentVersion: "0.1.2")
        guard case .updateAvailable(let release) = eval else {
            Issue.record("Expected updateAvailable, got \(eval)")
            return
        }

        #expect(release.version == "0.1.3")
        #expect(release.tagName == "v0.1.3")
        #expect(release.title == "DotSay v0.1.3")
        #expect(release.assetName == "DotSay-0.1.3-macOS-Universal.dmg")
        #expect(release.assetSizeBytes == 3100000)
        #expect(release.downloadURL?.absoluteString == "https://github.com/Jackupupup/DotSay/releases/download/v0.1.3/DotSay-0.1.3-macOS-Universal.dmg")
        #expect(release.publishedAt != nil)
        #expect(release.releaseNotes.contains("新增关于页与版本检查更新"))
        #expect(release.releaseNotes.contains("• 显示应用图标与版本号"))
        #expect(!release.releaseNotes.contains("English text here"))
        #expect(!release.releaseNotes.contains("首次打开说明"))

        // Same version -> up to date
        let sameEval = try UpdateChecker.parseLatestRelease(data: Data(json.utf8), currentVersion: "0.1.3")
        #expect(sameEval == .upToDate)

        // Newer local version -> up to date
        let newerLocalEval = try UpdateChecker.parseLatestRelease(data: Data(json.utf8), currentVersion: "0.2.0")
        #expect(newerLocalEval == .upToDate)
    }

    @Test func parseLatestReleaseIgnoresDraftPrereleaseAndRejectsUntrustedURLs() throws {
        let prereleaseJSON = """
        {
          "tag_name": "v0.2.0-beta.1",
          "html_url": "https://github.com/Jackupupup/DotSay/releases/tag/v0.2.0-beta.1",
          "draft": false,
          "prerelease": true
        }
        """
        let preEval = try UpdateChecker.parseLatestRelease(data: Data(prereleaseJSON.utf8), currentVersion: "0.1.2")
        #expect(preEval == .upToDate)

        let untrustedHTMLJSON = """
        {
          "tag_name": "v0.9.0",
          "html_url": "https://evil.example.com/fake-release",
          "draft": false,
          "prerelease": false
        }
        """
        #expect(throws: UpdateCheckError.untrustedReleaseURL) {
            _ = try UpdateChecker.parseLatestRelease(data: Data(untrustedHTMLJSON.utf8), currentVersion: "0.1.2")
        }

        // Untrusted asset URL is stripped while keeping trusted release page URL
        let untrustedAssetJSON = """
        {
          "tag_name": "v0.1.5",
          "html_url": "https://github.com/Jackupupup/DotSay/releases/tag/v0.1.5",
          "assets": [
            {
              "name": "DotSay-0.1.5-macOS-Universal.dmg",
              "size": 1000,
              "browser_download_url": "https://evil.example.com/malware.dmg"
            }
          ]
        }
        """
        let eval = try UpdateChecker.parseLatestRelease(data: Data(untrustedAssetJSON.utf8), currentVersion: "0.1.2")
        guard case .updateAvailable(let release) = eval else {
            Issue.record("Expected updateAvailable")
            return
        }
        #expect(release.downloadURL == nil)
        #expect(release.assetName == nil)
        #expect(release.releasePageURL.absoluteString == "https://github.com/Jackupupup/DotSay/releases/tag/v0.1.5")
    }

    @MainActor
    @Test func updateCheckerStateMachineHandlesManualAndThrottledAutomaticChecks() async {
        let suiteName = "DotSayUpdateCheckerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let releaseJSON = """
        {
          "tag_name": "v0.1.3",
          "name": "DotSay v0.1.3",
          "html_url": "https://github.com/Jackupupup/DotSay/releases/tag/v0.1.3",
          "body": "修复若干问题"
        }
        """

        final class AtomicCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var _value = 0
            func increment() {
                lock.lock()
                _value += 1
                lock.unlock()
            }
            var value: Int {
                lock.lock()
                defer { lock.unlock() }
                return _value
            }
        }

        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let callCounter = AtomicCounter()

        let checker = UpdateChecker(
            fetcher: { request in
                callCounter.increment()
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (Data(releaseJSON.utf8), response)
            },
            currentVersionProvider: { "0.1.2" },
            userDefaults: defaults,
            nowProvider: { fixedNow }
        )

        // Manual check finds update
        let task1 = checker.checkForUpdates(userInitiated: true)
        await task1?.value
        #expect(callCounter.value == 1)
        #expect(checker.availableRelease?.version == "0.1.3")

        // Automatic check right after is throttled
        let task2 = checker.checkForUpdates(userInitiated: false)
        #expect(task2 == nil)
        #expect(callCounter.value == 1)

        // Automatic check failure stays silent (.idle) while manual failure surfaces message
        let failingDefaultsSuite = "DotSayUpdateCheckerFailTests-\(UUID().uuidString)"
        let failingDefaults = UserDefaults(suiteName: failingDefaultsSuite)!
        defer { failingDefaults.removePersistentDomain(forName: failingDefaultsSuite) }

        let failingChecker = UpdateChecker(
            fetcher: { request in
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 403,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (Data(), response)
            },
            currentVersionProvider: { "0.1.2" },
            userDefaults: failingDefaults,
            nowProvider: { fixedNow }
        )

        let autoFailTask = failingChecker.checkForUpdates(userInitiated: false)
        await autoFailTask?.value
        #expect(failingChecker.state == .idle)

        let manualFailTask = failingChecker.checkForUpdates(userInitiated: true)
        await manualFailTask?.value
        if case .failed(let msg) = failingChecker.state {
            #expect(msg.contains("频率受限"))
        } else {
            Issue.record("Expected failed state, got \(failingChecker.state)")
        }
    }

    @Test func autoCheckForUpdatesConfigDefaultsTrueAndRoundTrips() throws {
        let fresh = BehaviorConfig()
        #expect(fresh.autoCheckForUpdates == true)

        let legacy = try JSONDecoder().decode(BehaviorConfig.self, from: Data("{}".utf8))
        #expect(legacy.autoCheckForUpdates == true)

        var disabled = legacy
        disabled.autoCheckForUpdates = false
        let encoded = try JSONEncoder().encode(disabled)
        let decoded = try JSONDecoder().decode(BehaviorConfig.self, from: encoded)
        #expect(decoded.autoCheckForUpdates == false)
    }

    @Test func parseSHA256DigestNormalizesValidValuesAndRejectsInvalidOnes() {
        let upper = "SHA256:97979064AE22FA9B13C0D65B4546BA7C016580563A8941840701047D489893C2"
        #expect(
            UpdateChecker.parseSHA256Digest(upper)
                == "97979064ae22fa9b13c0d65b4546ba7c016580563a8941840701047d489893c2"
        )
        #expect(UpdateChecker.parseSHA256Digest("  sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  ")
            == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")

        #expect(UpdateChecker.parseSHA256Digest(nil) == nil)
        #expect(UpdateChecker.parseSHA256Digest("") == nil)
        #expect(UpdateChecker.parseSHA256Digest("md5:0123456789abcdef0123456789abcdef") == nil)
        #expect(UpdateChecker.parseSHA256Digest("sha256:1234") == nil)
        #expect(UpdateChecker.parseSHA256Digest("sha256:zzzz9064ae22fa9b13c0d65b4546ba7c016580563a8941840701047d489893c2") == nil)
        #expect(UpdateChecker.parseSHA256Digest("97979064ae22fa9b13c0d65b4546ba7c016580563a8941840701047d489893c2") == nil)
    }

    @Test func parseLatestReleaseDecodesDigestAndFallsBackToZipAsset() throws {
        let dmgWithDigestJSON = """
        {
          "tag_name": "v0.1.4",
          "html_url": "https://github.com/Jackupupup/DotSay/releases/tag/v0.1.4",
          "assets": [
            {
              "name": "DotSay-0.1.4-macOS-Universal.dmg",
              "size": 3181274,
              "digest": "sha256:97979064AE22FA9B13C0D65B4546BA7C016580563A8941840701047D489893C2",
              "browser_download_url": "https://github.com/Jackupupup/DotSay/releases/download/v0.1.4/DotSay-0.1.4-macOS-Universal.dmg"
            }
          ]
        }
        """
        let dmgEval = try UpdateChecker.parseLatestRelease(data: Data(dmgWithDigestJSON.utf8), currentVersion: "0.1.3")
        guard case .updateAvailable(let dmgRelease) = dmgEval else {
            Issue.record("Expected updateAvailable for dmg")
            return
        }
        #expect(dmgRelease.assetFormat == .dmg)
        #expect(dmgRelease.assetSHA256 == "97979064ae22fa9b13c0d65b4546ba7c016580563a8941840701047d489893c2")

        let zipFallbackJSON = """
        {
          "tag_name": "v0.1.5",
          "html_url": "https://github.com/Jackupupup/DotSay/releases/tag/v0.1.5",
          "assets": [
            {
              "name": "checksums.txt",
              "size": 120,
              "browser_download_url": "https://github.com/Jackupupup/DotSay/releases/download/v0.1.5/checksums.txt"
            },
            {
              "name": "DotSay-0.1.5-arm64.zip",
              "size": 2200000,
              "browser_download_url": "https://github.com/Jackupupup/DotSay/releases/download/v0.1.5/DotSay-0.1.5-arm64.zip"
            },
            {
              "name": "DotSay-0.1.5-macOS-Universal.zip",
              "size": 3000000,
              "digest": "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
              "browser_download_url": "https://github.com/Jackupupup/DotSay/releases/download/v0.1.5/DotSay-0.1.5-macOS-Universal.zip"
            }
          ]
        }
        """
        let zipEval = try UpdateChecker.parseLatestRelease(data: Data(zipFallbackJSON.utf8), currentVersion: "0.1.3")
        guard case .updateAvailable(let zipRelease) = zipEval else {
            Issue.record("Expected updateAvailable for zip fallback")
            return
        }
        #expect(zipRelease.assetName == "DotSay-0.1.5-macOS-Universal.zip")
        #expect(zipRelease.assetFormat == .zip)
        #expect(zipRelease.assetSHA256 == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
    }
}
