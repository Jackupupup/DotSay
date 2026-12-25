import AppKit
import Foundation

public struct SemanticVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public enum PrereleaseIdentifier: Comparable, Equatable, Hashable, Sendable {
        case numeric(Int)
        case alphanumeric(String)

        public static func < (lhs: PrereleaseIdentifier, rhs: PrereleaseIdentifier) -> Bool {
            switch (lhs, rhs) {
            case let (.numeric(a), .numeric(b)):
                return a < b
            case let (.alphanumeric(a), .alphanumeric(b)):
                return a < b
            case (.numeric, .alphanumeric):
                return true
            case (.alphanumeric, .numeric):
                return false
            }
        }
    }

    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [PrereleaseIdentifier]
    public let rawPrerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: [PrereleaseIdentifier] = [], rawPrerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
        self.rawPrerelease = rawPrerelease
    }

    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Strip build metadata (+...)
        let withoutBuild: String
        if let plusIdx = trimmed.firstIndex(of: "+") {
            withoutBuild = String(trimmed[..<plusIdx])
        } else {
            withoutBuild = trimmed
        }

        // Split prerelease (-...)
        let corePart: String
        let prereleaseRaw: String?
        if let dashIdx = withoutBuild.firstIndex(of: "-") {
            corePart = String(withoutBuild[..<dashIdx])
            let pre = String(withoutBuild[withoutBuild.index(after: dashIdx)...])
            guard !pre.isEmpty else { return nil }
            prereleaseRaw = pre
        } else {
            corePart = withoutBuild
            prereleaseRaw = nil
        }

        let coreSegments = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(coreSegments.count) else { return nil }

        var nums: [Int] = []
        nums.reserveCapacity(3)
        for seg in coreSegments {
            guard !seg.isEmpty, seg.allSatisfy(\.isASCII), seg.allSatisfy(\.isNumber),
                  let value = Int(seg), value >= 0 else {
                return nil
            }
            nums.append(value)
        }

        var preIdentifiers: [PrereleaseIdentifier] = []
        if let pre = prereleaseRaw {
            let parts = pre.split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty else { return nil }
            for part in parts {
                guard !part.isEmpty else { return nil }
                if part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber), let n = Int(part) {
                    preIdentifiers.append(.numeric(n))
                } else {
                    preIdentifiers.append(.alphanumeric(String(part)))
                }
            }
        }

        self.major = nums[0]
        self.minor = nums[1]
        self.patch = nums.count == 3 ? nums[2] : 0
        self.prerelease = preIdentifiers
        self.rawPrerelease = prereleaseRaw
    }

    public var isPrerelease: Bool {
        !prerelease.isEmpty
    }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        if let rawPrerelease, !rawPrerelease.isEmpty {
            return "\(base)-\(rawPrerelease)"
        }
        return base
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true):
            return false
        case (false, true):
            return true
        case (true, false):
            return false
        case (false, false):
            for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
                return a < b
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }
}

public enum AppMetadata {
    public static let fallbackShortVersion = "0.2.0"
    public static let fallbackBuildNumber = "10"
    public static let repositoryOwner = "Jackupupup"
    public static let repositoryName = "DotSay"
    public static let repositorySlug = "\(repositoryOwner)/\(repositoryName)"

    public static let repositoryURL = URL(string: "https://github.com/\(repositorySlug)")!
    public static let releasesURL = URL(string: "https://github.com/\(repositorySlug)/releases")!
    public static let issuesURL = URL(string: "https://github.com/\(repositorySlug)/issues")!
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/\(repositorySlug)/releases/latest")!

    public static func displayName(in bundle: Bundle = .main) -> String {
        if let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "DotSay"
    }

    public static func shortVersion(in bundle: Bundle = .main) -> String {
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return fallbackShortVersion
    }

    public static func buildNumber(in bundle: Bundle = .main) -> String {
        if let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            let trimmed = build.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return fallbackBuildNumber
    }

    public static var shortVersion: String {
        shortVersion(in: .main)
    }

    public static var buildNumber: String {
        buildNumber(in: .main)
    }

    public static var formattedVersion: String {
        "v\(shortVersion)"
    }

    public static var formattedVersionWithBuild: String {
        "v\(shortVersion) (\(buildNumber))"
    }

    @MainActor
    public static var appIconImage: NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApp?.applicationIconImage
    }
}
