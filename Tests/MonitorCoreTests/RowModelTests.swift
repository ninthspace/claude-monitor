import Foundation
import Testing

@testable import MonitorCore

@Suite("Attention count, title and row model")
struct RowModelTests {
    static var fixtures: URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent("sessions")
    }

    static func sample() -> [Session] { SessionDecoder.decode(directory: fixtures).sessions }

    static func session(_ pid: Int32, _ status: String, cwd: String = "/x/p", name: String? = nil,
                        waitingFor: String? = nil, updated: Double? = nil) -> Session {
        Session(pid: pid, sessionId: "s\(pid)", cwd: cwd, status: status, name: name, waitingFor: waitingFor,
                statusUpdatedAt: updated.map { Date(timeIntervalSince1970: $0) })
    }

    @Test("attentionCount counts only waiting sessions")
    func attentionCountsWaiting() {
        let sessions = ["waiting", "waiting", "busy", "idle", "compacting"].enumerated().map {
            Self.session(Int32($0.offset + 1), $0.element)
        }
        #expect(Summary.attentionCount(sessions) == 2)
    }

    @Test("title is the symbol alone for 0, and the count in the alert style for 1 and 3")
    func titleModel() {
        #expect(Summary.title(attention: 0) == TitleModel(count: nil, alert: false))
        #expect(Summary.title(attention: 0).text == TitleModel.symbol)
        #expect(Summary.title(attention: 1) == TitleModel(count: 1, alert: true))
        #expect(Summary.title(attention: 3) == TitleModel(count: 3, alert: true))
        #expect(Summary.title(attention: 3).text == "\(TitleModel.symbol) 3")
    }

    @Test("two sessions sharing a cwd are both listed, each with its name")
    func sharedCwdBothListed() {
        let shared = "/Users/user/Work/git/project-a"
        let sessions = Self.sample() + [
            Self.session(2001, "idle", cwd: shared, name: "session-x"),
            Self.session(2002, "idle", cwd: shared, name: "session-y"),
        ]
        let rows = RowModel.rows(sessions, counts: [:], terminals: [:])
        #expect(rows.count == 9)
        let x = rows.first { $0.pid == 2001 }, y = rows.first { $0.pid == 2002 }
        #expect(x?.name == "session-x")
        #expect(y?.name == "session-y")
        #expect(x?.directory == "project-a")
    }

    @Test("row fields: directory, name only when cwd is shared, state, subagents, terminal, tooltip")
    func rowFields() {
        let shared = "/Users/user/Work/git/project-a"
        let sessions = Self.sample() + [
            Self.session(2001, "idle", cwd: shared, name: "session-x"),
            Self.session(2101, "waiting", cwd: "/w/a"),
            Self.session(2102, "busy", cwd: "/w/b"),
            Self.session(2103, "compacting", cwd: "/w/c"),
        ]
        let byPid = Dictionary(uniqueKeysWithValues: RowModel.rows(
            sessions, counts: ["s2101": .count(3), "s2102": .count(0)], terminals: [1005: "Ghostty"]
        ).map { ($0.pid, $0) })
        let waiting = byPid[1005]!
        #expect(waiting.state == "waiting — input needed")
        #expect(waiting.terminal == "Ghostty")
        #expect(waiting.directory == "project-e")
        #expect(waiting.tooltip == "/Users/user/Work/git/project-e")
        #expect(waiting.name == nil)
        #expect(waiting.subagents == "–")
        #expect(byPid[1001]!.name == "session-1")
        #expect(byPid[2001]!.name == "session-x")
        #expect(byPid[1002]!.name == nil)
        #expect(byPid[2101]!.state == "waiting")
        #expect(byPid[2101]!.subagents == "3")
        #expect(byPid[2102]!.state == "busy")
        #expect(byPid[2102]!.subagents == "0")
        #expect(byPid[1002]!.state == "idle")
        #expect(byPid[2103]!.state == "compacting")
        #expect(byPid[2103]!.terminal == "—")
    }

    @Test("rows are ordered waiting, busy, idle, other; then statusUpdatedAt descending; then pid")
    func ordering() {
        let sessions = Self.sample() + [Self.session(2103, "compacting", cwd: "/w/c", updated: 1)]
        let pids = RowModel.rows(sessions, counts: [:], terminals: [:]).map(\.pid)
        #expect(pids == [1005, 1007, 1004, 1002, 1006, 1001, 1003, 2103])
    }

    @Test("within a group, nil statusUpdatedAt sorts last and equal times fall back to pid")
    func tieBreaks() {
        let sessions = [
            Self.session(5, "idle", updated: nil), Self.session(3, "idle", updated: 10),
            Self.session(4, "idle", updated: 10), Self.session(2, "idle", updated: 20),
        ]
        #expect(RowModel.rows(sessions, counts: [:], terminals: [:]).map(\.pid) == [2, 3, 4, 5])
    }
}
