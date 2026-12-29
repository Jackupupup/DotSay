import Foundation
import Combine
import AppKit

public struct DiagnosticEvent: Codable, Identifiable, Equatable {
    public let id: UUID
    public let date: Date
    public let session: UUID
    public let stage: String
    public let details: [String: String]
}

/// Metadata only. Never pass transcripts, AX values, window titles, URLs or service responses.
@MainActor
public final class DiagnosticLogStore: ObservableObject {
    public static let shared = DiagnosticLogStore()
    public static let maxEntries = 500
    @Published public private(set) var events: [DiagnosticEvent] = []
    @Published public private(set) var storageFailed = false
    public let fileURL: URL

    public init(fileURL: URL = ConfigStore.defaultFileURL.deletingLastPathComponent().appendingPathComponent("diagnostics.json")) {
        self.fileURL = fileURL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                let data = try Data(contentsOf: fileURL)
                events = Array(try JSONDecoder().decode([DiagnosticEvent].self, from: data).suffix(Self.maxEntries))
            } catch { storageFailed = true }
        }
    }

    public func record(_ stage: String, session: UUID, _ details: [String: String] = [:]) {
        let safeDetails = details.mapValues { String(LogSanitizer.redactSecrets(in: $0).prefix(160)) }
        events.append(DiagnosticEvent(id: UUID(), date: Date(), session: session, stage: stage, details: safeDetails))
        events = Array(events.suffix(Self.maxEntries))
        save()
    }

    public func clear() {
        events.removeAll()
        save()
    }

    public func report() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let body = (try? encoder.encode(events)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return "DotSay \(AppMetadata.formattedVersionWithBuild)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n诊断元数据（不含正文）。verified 表示读回确认上屏，sent 表示已发出粘贴事件，sent_unverified 表示已尝试但未做读回确认。\n\(body)"
    }

    /// Does not read field values, selection text, window titles or clipboard contents.
    public func recordFocus(_ stage: String, session: UUID, extra: [String: String] = [:]) {
        let app = NSWorkspace.shared.frontmostApplication
        let ax = PermissionManager.accessibilityGranted
        let restricted = AXTextReader.isAccessibilityRestrictedApp(bundleID: app?.bundleIdentifier, appName: app?.localizedName)
        let focused = ax && !restricted ? AXTextReader.focusedElement(for: app?.processIdentifier) : nil
        var details = extra
        details["bundleID"] = app?.bundleIdentifier ?? "unknown"
        details["pid"] = app.map { String($0.processIdentifier) } ?? "unknown"
        details["accessibilityGranted"] = String(ax)
        details["secureEventInput"] = String(SmartPaster.isSecureEventInputEnabled())
        details["axRestricted"] = String(restricted)
        let assumedEditable = AXTextReader.shouldAssumeEditableApp(
            bundleID: app?.bundleIdentifier,
            appName: app?.localizedName,
            executableName: app?.executableURL?.lastPathComponent,
            activationPolicy: app?.activationPolicy
        )
        details["assumedEditableApp"] = String(assumedEditable)
        details["focusedRole"] = focused.map(AXTextReader.roleName) ?? "unavailable"
        details["containerRole"] = focused.map { AXTextReader.roleName(of: AXTextReader.resolveEditableContainer(from: $0)) } ?? "unavailable"
        record(stage, session: session, details)
    }

    private func save() {
        do {
            try SecureFileWriter.writeAtomically(JSONEncoder().encode(events), to: fileURL)
            storageFailed = false
        } catch { storageFailed = true }
    }
}
