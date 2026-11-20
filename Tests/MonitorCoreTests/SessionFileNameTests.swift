import Foundation
import Testing

@testable import MonitorCore

@Suite("Session file names")
struct SessionFileNameTests {
    @Test("Only canonical <pid>.json names are session files; others are skipped, so pids stay unique")
    func onlyCanonicalNames() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-names-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let body = #"{"pid":1001,"sessionId":"s","cwd":"/tmp/a","status":"idle"}"#
        for name in ["1001.json", "01001.json", "+1001.json", "notes.json", ".json", "0.json", "-5.json"] {
            try Data(body.utf8).write(to: dir.appendingPathComponent(name))
        }
        let result = SessionDecoder.decode(directory: dir)
        #expect(result.sessions.map(\.pid) == [1001])
        #expect(result.failures.isEmpty)
        #expect(SessionDecoder.canonicalPid(fileName: "1001.json") == 1001)
        #expect(SessionDecoder.canonicalPid(fileName: "01001.json") == nil)
    }
}
