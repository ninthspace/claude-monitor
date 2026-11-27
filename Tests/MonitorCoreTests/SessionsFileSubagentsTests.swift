import Foundation
import Testing

@testable import MonitorCore

/// Each `sessions.json` entry carries its running subagent count, null when the hooks cannot report it.
@Suite("SessionsFile subagent counts")
struct SessionsFileSubagentsTests {
    typealias Fixture = SessionsFileTests_01_02_epic_claude_monitor_sessions_1

    @Test("entries carry the subagent count, null when unknown, and a change rewrites the file")
    func subagentCounts() throws {
        let sessions = [
            Fixture.session(801, "idle", cwd: "/tmp/a"),
            Fixture.session(802, "busy", cwd: "/tmp/b"),
            Fixture.session(803, "idle", cwd: "/tmp/c"),
        ]
        var snapshot = Fixture.snapshot(sessions, terminals: [:])
        snapshot.rows = RowModel.rows(
            sessions, counts: [sessions[0].sessionId: .count(2), sessions[1].sessionId: .count(0)], terminals: [:])

        let dir = try Fixture.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = SessionsFile.encode(snapshot: snapshot, titles: [:], appPid: Fixture.appPid, now: Fixture.now)
        #expect(SessionsFile.write(file, to: dir))
        let entries = try Fixture.sessionsArray(Fixture.readJSON(dir))
        #expect(try Fixture.entry(entries, pid: 801)["subagents"] as? Int == 2)
        #expect(try Fixture.entry(entries, pid: 802)["subagents"] as? Int == 0)
        let unknown = try Fixture.entry(entries, pid: 803)
        #expect(unknown.keys.contains("subagents"))
        #expect(unknown["subagents"] is NSNull)

        snapshot.rows = RowModel.rows(sessions, counts: [sessions[0].sessionId: .count(1)], terminals: [:])
        let changed = SessionsFile.encode(snapshot: snapshot, titles: [:], appPid: Fixture.appPid, now: Fixture.now)
        #expect(SessionsFile.write(changed, to: dir))
    }
}
