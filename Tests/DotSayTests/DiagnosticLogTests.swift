import Foundation
import Testing
@testable import DotSayCore

@Suite("DiagnosticLog")
@MainActor
struct DiagnosticLogTests {
    @Test func persistsBoundedTimelineAndClearsAcrossRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("diagnostics.json")
        // Seed an oversized previous log to test retention without hundreds of disk syncs.
        let session = UUID()
        let events = (0..<510).map { index in
            DiagnosticEvent(id: UUID(), date: Date(), session: session, stage: "step", details: ["index": String(index)])
        }
        try SecureFileWriter.writeAtomically(JSONEncoder().encode(events), to: url)
        let log = DiagnosticLogStore(fileURL: url)
        #expect(log.events.count == DiagnosticLogStore.maxEntries)
        #expect(log.events.first?.details["index"] == "10")
        log.record("delivery", session: session, ["outcome": "no_editable_input_detected"])
        #expect(log.events.count == DiagnosticLogStore.maxEntries)
        #expect(log.events.first?.details["index"] == "11")
        let restored = DiagnosticLogStore(fileURL: url)
        #expect(restored.events == log.events)
        #expect(restored.events.last?.session == session)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(log.report().contains("no_editable_input_detected"))
        log.clear()
        #expect(DiagnosticLogStore(fileURL: url).events.isEmpty)
    }

    @Test func redactsDefensivelyAndReportsWriteFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = DiagnosticLogStore(fileURL: directory.appendingPathComponent("diagnostics.json"))
        log.record("test", session: UUID(), ["metadata": "Bearer syntheticExampleValue12345", "long": String(repeating: "x", count: 300)])
        #expect(!log.report().contains("syntheticExampleValue12345"))
        #expect(log.events.last?.details["long"]?.count == 160)
        // A regular file cannot serve as a parent directory.
        let invalid = DiagnosticLogStore(fileURL: log.fileURL.appendingPathComponent("invalid.json"))
        invalid.record("test", session: UUID())
        #expect(invalid.storageFailed)
        #expect(invalid.events.count == 1)
    }
}
