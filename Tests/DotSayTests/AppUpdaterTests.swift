import Foundation
import Testing
@testable import DotSayCore

@Suite("AppUpdater")
struct AppUpdaterTests {
    @Test func redirectAllowlistPermitsOnlyTrustedGitHubHTTPSHostsOnPort443() {
        let allowed = [
            "https://github.com/Jackupupup/DotSay/releases/download/v0.1.3/DotSay.dmg",
            "https://objects.githubusercontent.com/github-production-release-asset-2e65be/file",
            "https://release-assets.githubusercontent.com/github-production-release-asset/123",
            "https://github-releases.githubusercontent.com/123/DotSay.dmg",
            "https://github.com:443/Jackupupup/DotSay/releases/download/v0.1.3/DotSay.dmg"
        ]
        for raw in allowed {
            #expect(GitHubDownloadRedirectDelegate.isAllowedDownloadRedirectURL(URL(string: raw)!) == true)
        }

        let blocked = [
            "http://github.com/Jackupupup/DotSay/releases/download/v0.1.3/DotSay.dmg",
            "http://release-assets.githubusercontent.com/file",
            "https://github.com:8443/Jackupupup/DotSay/releases/download/v0.1.3/DotSay.dmg",
            "https://evil-github.com/DotSay.dmg",
            "https://release-assets.githubusercontent.com.evil.example/DotSay.dmg",
            "https://example.com/DotSay.dmg"
        ]
        for raw in blocked {
            #expect(GitHubDownloadRedirectDelegate.isAllowedDownloadRedirectURL(URL(string: raw)!) == false)
        }
    }

    @Test func computeSHA256MatchesKnownVector() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DotSaySHA256Test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.txt")
        try Data("abc".utf8).write(to: fileURL)

        let digest = try AppUpdater.computeSHA256(of: fileURL)
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func codeSignatureParserHandlesAdHocAppleDevelopmentAndDeveloperID() {
        let adHocStderr = """
        Executable=/Applications/DotSay.app/Contents/MacOS/DotSay
        Identifier=com.dotsay.app
        Format=app bundle with Mach-O universal (x86_64 arm64)
        Signature=adhoc
        TeamIdentifier=not set
        """
        let adHoc = CodeSignatureInfo.parse(codesignStderr: adHocStderr)
        #expect(adHoc.identifier == "com.dotsay.app")
        #expect(adHoc.teamIdentifier == nil)
        #expect(adHoc.authorities.isEmpty)
        #expect(adHoc.isAdHoc == true)
        #expect(adHoc.isDeveloperIDApplication == false)
        #expect(adHoc.isAppleDevelopment == false)

        let devStderr = """
        Executable=/Applications/DotSay.app/Contents/MacOS/DotSay
        Identifier=com.dotsay.app
        Signature size=4795
        Authority=Apple Development: example@example.com (ABCDEF1234)
        Authority=Apple Worldwide Developer Relations Certification Authority
        Authority=Apple Root CA
        TeamIdentifier=5R3SX8549V
        """
        let dev = CodeSignatureInfo.parse(codesignStderr: devStderr)
        #expect(dev.identifier == "com.dotsay.app")
        #expect(dev.teamIdentifier == "5R3SX8549V")
        #expect(dev.isAdHoc == false)
        #expect(dev.isAppleDevelopment == true)
        #expect(dev.isDeveloperIDApplication == false)

        let devIDStderr = """
        Executable=/Applications/DotSay.app/Contents/MacOS/DotSay
        Identifier=com.dotsay.app
        Authority=Developer ID Application: Example Corp (TEAM123456)
        Authority=Developer ID Certification Authority
        Authority=Apple Root CA
        TeamIdentifier=TEAM123456
        """
        let devID = CodeSignatureInfo.parse(codesignStderr: devIDStderr)
        #expect(devID.identifier == "com.dotsay.app")
        #expect(devID.teamIdentifier == "TEAM123456")
        #expect(devID.isAdHoc == false)
        #expect(devID.isDeveloperIDApplication == true)
        #expect(devID.isAppleDevelopment == false)
    }

    @Test func signatureCompatibilityMatrixEnforcesAntiDowngradeRules() throws {
        let devIDTeamA = CodeSignatureInfo(
            identifier: "com.dotsay.app",
            teamIdentifier: "TEAM_A",
            authorities: ["Developer ID Application: Team A (TEAM_A)"],
            isAdHoc: false
        )
        let devIDTeamA2 = CodeSignatureInfo(
            identifier: "com.dotsay.app",
            teamIdentifier: "TEAM_A",
            authorities: ["Developer ID Application: Team A (TEAM_A)"],
            isAdHoc: false
        )
        let devIDTeamB = CodeSignatureInfo(
            identifier: "com.dotsay.app",
            teamIdentifier: "TEAM_B",
            authorities: ["Developer ID Application: Team B (TEAM_B)"],
            isAdHoc: false
        )
        let adHoc = CodeSignatureInfo(
            identifier: "com.dotsay.app",
            teamIdentifier: nil,
            authorities: [],
            isAdHoc: true
        )
        let appleDevA = CodeSignatureInfo(
            identifier: "com.dotsay.app",
            teamIdentifier: "TEAM_DEV",
            authorities: ["Apple Development: Dev A (DEV1)"],
            isAdHoc: false
        )

        // 1. Developer ID same team -> preserved
        let sameTeam = try AppUpdater.evaluateSignatureCompatibility(current: devIDTeamA, candidate: devIDTeamA2)
        #expect(sameTeam == .preserved(teamIdentifier: "TEAM_A"))
        #expect(sameTeam.preservesPermissions == true)

        // 2. Developer ID different team -> blocked
        #expect(throws: AppUpdaterError.signatureDowngradeBlocked) {
            _ = try AppUpdater.evaluateSignatureCompatibility(current: devIDTeamA, candidate: devIDTeamB)
        }

        // 3. Developer ID -> ad-hoc downgrade -> blocked
        #expect(throws: AppUpdaterError.signatureDowngradeBlocked) {
            _ = try AppUpdater.evaluateSignatureCompatibility(current: devIDTeamA, candidate: adHoc)
        }

        // 4. ad-hoc -> ad-hoc -> requires permission regrant
        let adHocToAdHoc = try AppUpdater.evaluateSignatureCompatibility(current: adHoc, candidate: adHoc)
        if case .requiresPermissionRegrant = adHocToAdHoc {
            #expect(adHocToAdHoc.preservesPermissions == false)
        } else {
            Issue.record("Expected requiresPermissionRegrant, got \(adHocToAdHoc)")
        }

        // 5. ad-hoc -> Developer ID -> upgradedToSigned
        let adHocUpgrade = try AppUpdater.evaluateSignatureCompatibility(current: adHoc, candidate: devIDTeamA)
        #expect(adHocUpgrade == .upgradedToSigned(teamIdentifier: "TEAM_A"))

        // 6. Apple Development same cert -> preserved
        let appleDevSame = try AppUpdater.evaluateSignatureCompatibility(current: appleDevA, candidate: appleDevA)
        #expect(appleDevSame == .preserved(teamIdentifier: "TEAM_DEV"))

        // 7. Apple Development -> ad-hoc -> requires permission regrant
        let appleDevToAdHoc = try AppUpdater.evaluateSignatureCompatibility(current: appleDevA, candidate: adHoc)
        if case .requiresPermissionRegrant = appleDevToAdHoc {
            #expect(appleDevToAdHoc.preservesPermissions == false)
        } else {
            Issue.record("Expected requiresPermissionRegrant, got \(appleDevToAdHoc)")
        }
    }

    @Test func resolveInstallTargetHandlesStandardTranslocatedVolumeCLIAndReadOnly() throws {
        let appsDir = URL(fileURLWithPath: "/Applications", isDirectory: true)

        // Standard /Applications/DotSay.app
        let standard = try AppUpdater.resolveInstallTarget(
            currentBundleURL: URL(fileURLWithPath: "/Applications/DotSay.app"),
            applicationsDirectory: appsDir,
            isWritable: { _ in true },
            fileExists: { _ in true }
        )
        #expect(standard.targetAppURL.path == "/Applications/DotSay.app")
        #expect(standard.requiresLocationSwitchToApplications == false)

        // AppTranslocation -> /Applications/DotSay.app
        let translocated = try AppUpdater.resolveInstallTarget(
            currentBundleURL: URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/ABC/d/DotSay.app"),
            applicationsDirectory: appsDir,
            isWritable: { $0 == "/Applications" },
            fileExists: { _ in false }
        )
        #expect(translocated.targetAppURL.path == "/Applications/DotSay.app")
        #expect(translocated.requiresLocationSwitchToApplications == true)

        // Mounted volume -> /Applications/DotSay.app
        let fromVolume = try AppUpdater.resolveInstallTarget(
            currentBundleURL: URL(fileURLWithPath: "/Volumes/DotSay/DotSay.app"),
            applicationsDirectory: appsDir,
            isWritable: { $0 == "/Applications" },
            fileExists: { _ in false }
        )
        #expect(fromVolume.targetAppURL.path == "/Applications/DotSay.app")
        #expect(fromVolume.requiresLocationSwitchToApplications == true)

        // Non-.app binary -> unsupportedInstallLocation
        do {
            _ = try AppUpdater.resolveInstallTarget(
                currentBundleURL: URL(fileURLWithPath: "/Users/test/project/.build/debug/DotSay"),
                applicationsDirectory: appsDir,
                isWritable: { _ in true },
                fileExists: { _ in true }
            )
            Issue.record("Expected unsupportedInstallLocation error")
        } catch AppUpdaterError.unsupportedInstallLocation {
            // Expected
        }

        // Non-writable target -> notWritable
        do {
            _ = try AppUpdater.resolveInstallTarget(
                currentBundleURL: URL(fileURLWithPath: "/Applications/DotSay.app"),
                applicationsDirectory: appsDir,
                isWritable: { _ in false },
                fileExists: { _ in true }
            )
            Issue.record("Expected notWritable error")
        } catch AppUpdaterError.notWritable {
            // Expected
        }
    }

    @Test func pendingPostUpdateMarkerConsumesOnceAndIgnoresExpiredOrOlderVersions() {
        let suiteName = "DotSayPendingUpdateTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)

        // Matching version consumed once
        AppUpdater.recordPendingPostUpdate(
            fromVersion: "0.1.3",
            toVersion: "0.1.4",
            expectsPermissionRegrant: true,
            userDefaults: defaults,
            now: baseTime
        )
        let consumed = AppUpdater.consumePendingPostUpdateIfNeeded(
            currentVersion: "0.1.4",
            userDefaults: defaults,
            now: baseTime.addingTimeInterval(30)
        )
        #expect(consumed?.fromVersion == "0.1.3")
        #expect(consumed?.toVersion == "0.1.4")
        #expect(consumed?.expectsPermissionRegrant == true)

        // Second consume returns nil
        #expect(
            AppUpdater.consumePendingPostUpdateIfNeeded(
                currentVersion: "0.1.4",
                userDefaults: defaults,
                now: baseTime.addingTimeInterval(31)
            ) == nil
        )

        // Expired marker is ignored and cleared
        AppUpdater.recordPendingPostUpdate(
            fromVersion: "0.1.3",
            toVersion: "0.1.4",
            expectsPermissionRegrant: true,
            userDefaults: defaults,
            now: baseTime
        )
        #expect(
            AppUpdater.consumePendingPostUpdateIfNeeded(
                currentVersion: "0.1.4",
                userDefaults: defaults,
                now: baseTime.addingTimeInterval(601)
            ) == nil
        )
        #expect(
            AppUpdater.consumePendingPostUpdateIfNeeded(
                currentVersion: "0.1.4",
                userDefaults: defaults,
                now: baseTime.addingTimeInterval(10)
            ) == nil
        )

        // Older current version does not match
        AppUpdater.recordPendingPostUpdate(
            fromVersion: "0.1.3",
            toVersion: "0.1.4",
            expectsPermissionRegrant: true,
            userDefaults: defaults,
            now: baseTime
        )
        #expect(
            AppUpdater.consumePendingPostUpdateIfNeeded(
                currentVersion: "0.1.3",
                userDefaults: defaults,
                now: baseTime.addingTimeInterval(15)
            ) == nil
        )
    }

    @Test func extractValidateAndInspectSignedMockAppZipBundle() throws {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory
            .appendingPathComponent("DotSayUpdaterZipTest-\(UUID().uuidString)", isDirectory: true)
        let sourceApp = rootDir.appendingPathComponent("DotSay.app", isDirectory: true)
        let contentsDir = sourceApp.appendingPathComponent("Contents", isDirectory: true)
        let macOSDir = contentsDir.appendingPathComponent("MacOS", isDirectory: true)
        let stagingDir = rootDir.appendingPathComponent("staging", isDirectory: true)
        let zipURL = rootDir.appendingPathComponent("DotSay-0.1.4-macOS-Universal.zip", isDirectory: false)
        defer { try? fm.removeItem(at: rootDir) }

        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": "com.dotsay.app",
            "CFBundleExecutable": "DotSay",
            "CFBundleName": "DotSay",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "0.1.4",
            "CFBundleVersion": "5"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"))

        let execURL = macOSDir.appendingPathComponent("DotSay")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let signProc = Process()
        signProc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signProc.arguments = ["--force", "--sign", "-", "--identifier", "com.dotsay.app", sourceApp.path]
        try signProc.run()
        signProc.waitUntilExit()
        #expect(signProc.terminationStatus == 0)

        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zipProc.arguments = ["-c", "-k", "--keepParent", sourceApp.path, zipURL.path]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        let stagedApp = try AppUpdater.extractAppBundle(from: zipURL, format: .zip, into: stagingDir)
        let bundleVersion = try AppUpdater.validateStagedAppBundle(
            at: stagedApp,
            expectedBundleID: "com.dotsay.app",
            expectedVersion: "0.1.4"
        )
        #expect(bundleVersion == "5")

        let sigInfo = try AppUpdater.inspectCodeSignature(at: stagedApp)
        #expect(sigInfo.identifier == "com.dotsay.app")
        #expect(sigInfo.isAdHoc == true)

        // Version mismatch rejected
        #expect(throws: AppUpdaterError.versionMismatch(expected: "0.1.5", actual: "0.1.4")) {
            _ = try AppUpdater.validateStagedAppBundle(
                at: stagedApp,
                expectedBundleID: "com.dotsay.app",
                expectedVersion: "0.1.5"
            )
        }

        // Bundle ID mismatch rejected
        do {
            _ = try AppUpdater.validateStagedAppBundle(
                at: stagedApp,
                expectedBundleID: "com.other.app",
                expectedVersion: "0.1.4"
            )
            Issue.record("Expected invalidBundle error for mismatched bundle ID")
        } catch AppUpdaterError.invalidBundle {
            // Expected
        }
    }

    @Test func installHelperScriptUsesPositionalArgsWithRollbackAndRelaunch() {
        let script = AppUpdater.makeInstallHelperScript()
        #expect(script.hasPrefix("#!/bin/sh"))
        #expect(script.contains("PARENT_PID=\"$1\""))
        #expect(script.contains("STAGED_APP=\"$2\""))
        #expect(script.contains("TARGET_APP=\"$3\""))
        #expect(script.contains("STAGING_DIR=\"$4\""))
        #expect(script.contains("BACKUP_APP=\"$5\""))
        #expect(script.contains("mv \"$TARGET_APP\" \"$BACKUP_APP\""))
        #expect(script.contains("mv \"$STAGED_APP\" \"$TARGET_APP\""))
        #expect(script.contains("mv \"$BACKUP_APP\" \"$TARGET_APP\""))
        #expect(script.contains("open \"$TARGET_APP\" || open -n \"$TARGET_APP\""))
        #expect(!script.contains("/Applications/DotSay.app"))
    }

    @MainActor
    @Test func startUpdateRejectsReleaseWithoutSHA256Digest() {
        let releaseWithoutDigest = AppReleaseInfo(
            version: "0.1.5",
            tagName: "v0.1.5",
            title: "DotSay v0.1.5",
            releaseNotes: "",
            releasePageURL: URL(string: "https://github.com/Jackupupup/DotSay/releases/tag/v0.1.5")!,
            downloadURL: URL(string: "https://github.com/Jackupupup/DotSay/releases/download/v0.1.5/DotSay-0.1.5-macOS-Universal.dmg")!,
            assetName: "DotSay-0.1.5-macOS-Universal.dmg",
            assetSizeBytes: 3_500_000,
            assetSHA256: nil,
            publishedAt: nil
        )
        #expect(releaseWithoutDigest.supportsInAppInstall == false)

        let updater = AppUpdater(
            currentBundleURLProvider: { URL(fileURLWithPath: "/Applications/DotSay.app") },
            currentVersionProvider: { "0.1.4" }
        )
        updater.startUpdate(for: releaseWithoutDigest)
        guard case .failed(_, let message) = updater.installState else {
            Issue.record("Expected .failed state when assetSHA256 is nil, got \(updater.installState)")
            return
        }
        #expect(message == AppUpdaterError.missingChecksum.localizedDescription)
    }

    @Test func unsafeAssetNamesAndSymlinkedAppBundlesAreRejected() throws {
        #expect(UpdateChecker.isSafeAssetName("DotSay-0.1.5-macOS-Universal.dmg") == true)
        #expect(UpdateChecker.isSafeAssetName("../evil.dmg") == false)
        #expect(UpdateChecker.isSafeAssetName("sub/DotSay.dmg") == false)
        #expect(UpdateChecker.isSafeAssetName(".hidden.dmg") == false)
        #expect(UpdateChecker.isSafeAssetName("bad\0name.dmg") == false)

        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory
            .appendingPathComponent("DotSaySymlinkBundleTest-\(UUID().uuidString)", isDirectory: true)
        let realDir = rootDir.appendingPathComponent("real-target", isDirectory: true)
        let scanDir = rootDir.appendingPathComponent("scan", isDirectory: true)
        defer { try? fm.removeItem(at: rootDir) }

        try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: scanDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: scanDir.appendingPathComponent("DotSay.app"),
            withDestinationURL: realDir
        )

        #expect(AppUpdater.locateAppBundle(in: scanDir) == nil)
    }
}
