import Foundation
import Testing
@testable import DotSayCore

@Suite("DictionaryLearnLog")
struct DictionaryLearnLogTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dotsay-learnlog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func appendAndReadRoundTrip() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = DictionaryLearnEventLog(fileURL: dir.appendingPathComponent("events.jsonl"))

        log.record(DictionaryLearnEvent(action: .learned, source: "IGO", target: "ego", promotedToVocabulary: true))
        log.record(DictionaryLearnEvent(action: .undone, source: "Nick", target: "Nikki"))
        log.flush()

        let events = log.readAll()
        #expect(events.count == 2)
        #expect(events[0].action == .learned)
        #expect(events[0].promotedToVocabulary == true)
        #expect(events[1].action == .undone)
        #expect(events[1].target == "Nikki")

        let permissions = try FileManager.default.attributesOfItem(atPath: log.fileURL.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test func malformedLinesAreSkipped() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("events.jsonl")
        let good = try DictionaryLearnEventLog.makeEncoder().encode(DictionaryLearnEvent(action: .hit, source: "a", target: "b"))
        var data = good
        data.append(Data("\nnot json\n".utf8))
        data.append(good)
        try data.write(to: url)

        let log = DictionaryLearnEventLog(fileURL: url)
        #expect(log.readAll().count == 2)
    }

    @Test func csvEscapesQuotesCommasAndFormulas() {
        #expect(DictionaryLearnExport.csvEscape("plain") == "plain")
        #expect(DictionaryLearnExport.csvEscape("a,b") == "\"a,b\"")
        #expect(DictionaryLearnExport.csvEscape("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(DictionaryLearnExport.csvEscape("=HYPERLINK(\"x\")").hasPrefix("\"'="))
        #expect(DictionaryLearnExport.csvEscape("-1+2").hasPrefix("'-"))
    }

    @Test func exportWritesSingleCSVFile() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let events = [
            DictionaryLearnEvent(action: .learned, source: "IGO", target: "ego", note: "a,b"),
            DictionaryLearnEvent(action: .undone, source: "Nick", target: "Nikki")
        ]
        let url = dir.appendingPathComponent("out.csv")
        try DictionaryLearnExport.writeCSV(events: events, to: url)

        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files == ["out.csv"])

        let csv = try String(contentsOf: url, encoding: .utf8)
        #expect(csv.hasPrefix(DictionaryLearnExport.csvHeader.joined(separator: ",")))
        #expect(csv.contains("\"a,b\""))
        #expect(csv.split(separator: "\n").count == 3)

        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }
}
