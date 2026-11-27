import Foundation
import Testing

@testable import MonitorCore

/// Acceptance tests for 01-02-epic-claude-monitor-sessions Story 1: encode and write sessions.json.
@Suite("SessionsFile encode and write (01-02-epic-claude-monitor-sessions-1)")
struct SessionsFileTests_01_02_epic_claude_monitor_sessions_1 {
    // MARK: - Fixture helpers

    static let now = Date(timeIntervalSince1970: 1_795_087_809.728)
    static let appPid: Int32 = 4242
    static let ghostty = TerminalApp(
        bundlePath: "/Applications/Ghostty.app", name: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty")
    static let terminalApp = TerminalApp(
        bundlePath: "/System/Applications/Utilities/Terminal.app", name: "Terminal",
        bundleIdentifier: "com.apple.Terminal")

    static func session(_ pid: Int32, _ status: String, cwd: String, waitingFor: String? = nil) -> Session {
        Session(
            pid: pid, sessionId: "00000000-0000-4000-8000-\(String(format: "%012d", pid))", cwd: cwd,
            status: status, waitingFor: waitingFor)
    }

    /// A snapshot as `Monitor` builds it: sessions, their terminals, ttys and rows.
    static func snapshot(_ sessions: [Session], terminals: [Int32: TerminalApp]) -> Snapshot {
        var snapshot = Snapshot.empty
        snapshot.sessions = sessions
        snapshot.terminals = terminals
        snapshot.ttys = Dictionary(uniqueKeysWithValues: sessions.map { ($0.pid, "/dev/ttys\($0.pid % 1000)") })
        snapshot.rows = RowModel.rows(sessions, counts: [:], terminals: terminals.mapValues(\.name))
        return snapshot
    }

    static func tempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sessions-file-01-02-1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func fileURL(_ dir: URL) -> URL { dir.appendingPathComponent("sessions.json") }

    static func readJSON(_ dir: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: fileURL(dir))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Encodes, writes to a fresh directory and returns the parsed `sessions.json`.
    static func encodeAndRead(
        _ sessions: [Session], terminals: [Int32: TerminalApp], titles: [Int32: String]
    ) throws -> [String: Any] {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = SessionsFile.encode(
            snapshot: snapshot(sessions, terminals: terminals), titles: titles, appPid: appPid, now: now)
        #expect(SessionsFile.write(file, to: dir))
        return try readJSON(dir)
    }

    static func sessionsArray(_ json: [String: Any]) throws -> [[String: Any]] {
        try #require(json["sessions"] as? [[String: Any]])
    }

    static func entry(_ entries: [[String: Any]], pid: Int32) throws -> [String: Any] {
        try #require(entries.first { ($0["pid"] as? NSNumber)?.int32Value == pid })
    }

    static func attributes(_ dir: URL) throws -> (modified: Date, inode: UInt64) {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL(dir).path)
        let modified = try #require(attrs[.modificationDate] as? Date)
        let inode = try #require((attrs[.systemFileNumber] as? NSNumber)?.uint64Value)
        return (modified, inode)
    }

    static func contents(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    // MARK: - Fields

    @Test("every session is listed with all its fields, and the file has version, updatedAt and appPid")
    func everySessionWithFields() throws {
        let sessions = [
            Self.session(101, "waiting", cwd: "/Users/user/Work/git/project-a", waitingFor: "permission"),
            Self.session(102, "busy", cwd: "/Users/user/Work/git/project-b"),
            Self.session(103, "idle", cwd: "/Users/user/Work/git/project-c"),
        ]
        let terminals: [Int32: TerminalApp] = [101: Self.ghostty, 102: Self.terminalApp, 103: Self.ghostty]
        let titles: [Int32: String] = [101: "Fix the build", 103: "Write docs"]
        let json = try Self.encodeAndRead(sessions, terminals: terminals, titles: titles)

        #expect(json["version"] is NSNumber)
        #expect(json["updatedAt"] != nil)
        #expect(!(json["updatedAt"] is NSNull))
        #expect((json["appPid"] as? NSNumber)?.int32Value == Self.appPid)

        let entries = try Self.sessionsArray(json)
        #expect(entries.count == 3)
        #expect(Set(entries.compactMap { ($0["pid"] as? NSNumber)?.int32Value }) == [101, 102, 103])

        let a = try Self.entry(entries, pid: 101)
        #expect(a["sessionId"] as? String == "00000000-0000-4000-8000-000000000101")
        #expect(a["cwd"] as? String == "/Users/user/Work/git/project-a")
        #expect(a["folder"] as? String == "project-a")
        #expect(a["state"] as? String == "waiting")
        #expect(a["waitingFor"] as? String == "permission")
        #expect(a["title"] as? String == "Fix the build")
        #expect(a["displayName"] as? String == "Fix the build")
        #expect(a["terminal"] as? String == "Ghostty")

        let b = try Self.entry(entries, pid: 102)
        #expect(b["sessionId"] as? String == "00000000-0000-4000-8000-000000000102")
        #expect(b["cwd"] as? String == "/Users/user/Work/git/project-b")
        #expect(b["folder"] as? String == "project-b")
        #expect(b["state"] as? String == "busy")
        #expect(b["terminal"] as? String == "Terminal")
        if let waitingFor = b["waitingFor"] { #expect(waitingFor is NSNull) }

        let c = try Self.entry(entries, pid: 103)
        #expect(c["state"] as? String == "idle")
        #expect(c["folder"] as? String == "project-c")
        #expect(c["title"] as? String == "Write docs")
        #expect(c["displayName"] as? String == "Write docs")
        #expect(c["terminal"] as? String == "Ghostty")
    }

    @Test("sessions distinct by pid that share cwd, state and title are all listed")
    func distinctPidsSharingAttributesAllListed() throws {
        let shared = "/Users/user/Work/git/project-a"
        let sessions = [
            Self.session(201, "idle", cwd: shared),
            Self.session(202, "idle", cwd: shared),
            Self.session(203, "idle", cwd: shared),
        ]
        let terminals: [Int32: TerminalApp] = [201: Self.ghostty, 202: Self.ghostty, 203: Self.ghostty]
        let titles: [Int32: String] = [201: "same", 202: "same", 203: "same"]
        let entries = try Self.sessionsArray(Self.encodeAndRead(sessions, terminals: terminals, titles: titles))
        #expect(entries.compactMap { ($0["pid"] as? NSNumber)?.int32Value } == [201, 202, 203])
        #expect(Set(entries.compactMap { $0["sessionId"] as? String }).count == 3)
    }

    // MARK: - Order

    @Test("displayName case-insensitively, then pid, whatever the state")
    func ordering() throws {
        // "alpha" and "Beta": case-sensitive order puts "Beta" first. "alpha" comes from a title over a folder
        // that sorts last, and is idle while "Beta" is busy, so neither folder nor state order gives the answer.
        // Two sessions named "gamma" are passed with the higher pid first. The waiting session's name sorts last,
        // so it comes last (FR3 as amended 2026-11-26: no waiting-first group).
        let sessions = [
            Self.session(340, "idle", cwd: "/w/gamma"),
            Self.session(330, "idle", cwd: "/w/gamma"),
            Self.session(305, "busy", cwd: "/w/Beta"),
            Self.session(320, "idle", cwd: "/w/zzz-folder"),
            Self.session(310, "waiting", cwd: "/w/zeta", waitingFor: "input"),
        ]
        let terminals = Dictionary(uniqueKeysWithValues: sessions.map { ($0.pid, Self.ghostty) })
        let titles: [Int32: String] = [320: "alpha"]
        let entries = try Self.sessionsArray(Self.encodeAndRead(sessions, terminals: terminals, titles: titles))
        #expect(entries.compactMap { ($0["pid"] as? NSNumber)?.int32Value } == [320, 305, 330, 340, 310])
        #expect(entries.compactMap { $0["displayName"] as? String } == ["alpha", "Beta", "gamma", "gamma", "zeta"])
    }

    @Test("waiting sessions are not grouped ahead of an idle session whose displayName sorts before them")
    func orderingWithinWaiting() throws {
        // Waiting-first order would give [430, 420, 410]; alphabetical order puts the idle "aaa" first.
        let sessions = [
            Self.session(410, "idle", cwd: "/w/aaa"),
            Self.session(420, "waiting", cwd: "/w/Zulu"),
            Self.session(430, "waiting", cwd: "/w/mike"),
        ]
        let terminals = Dictionary(uniqueKeysWithValues: sessions.map { ($0.pid, Self.ghostty) })
        let entries = try Self.sessionsArray(Self.encodeAndRead(sessions, terminals: terminals, titles: [:]))
        #expect(entries.compactMap { ($0["pid"] as? NSNumber)?.int32Value } == [410, 430, 420])
    }

    // MARK: - Titles

    @Test("title is the pid's value in titles as given; with no title, title is null and displayName is the folder")
    func titles() throws {
        let sessions = [
            Self.session(501, "idle", cwd: "/Users/user/Work/git/project-a"),
            Self.session(502, "busy", cwd: "/Users/user/Work/git/project-b"),
        ]
        let terminals: [Int32: TerminalApp] = [501: Self.ghostty, 502: Self.ghostty]
        // 502 has no title; the entry for a pid that is not a session does not give it one.
        let titles: [Int32: String] = [501: "  Refactor: the parser — part 2 ", 999: "project-b title"]
        let entries = try Self.sessionsArray(Self.encodeAndRead(sessions, terminals: terminals, titles: titles))

        let titled = try Self.entry(entries, pid: 501)
        #expect(titled["title"] as? String == "  Refactor: the parser — part 2 ")
        #expect(titled["displayName"] as? String == "  Refactor: the parser — part 2 ")
        #expect(titled["folder"] as? String == "project-a")

        let untitled = try Self.entry(entries, pid: 502)
        #expect(untitled.keys.contains("title"))
        #expect(untitled["title"] is NSNull)
        #expect(untitled["displayName"] as? String == "project-b")
    }

    // MARK: - State

    @Test("a status other than waiting, busy or idle passes through as state")
    func rawStatusPassesThrough() throws {
        let sessions = [
            Self.session(601, "compacting", cwd: "/w/a"),
            Self.session(602, "some-future-status", cwd: "/w/b"),
        ]
        let terminals: [Int32: TerminalApp] = [601: Self.ghostty, 602: Self.ghostty]
        let entries = try Self.sessionsArray(Self.encodeAndRead(sessions, terminals: terminals, titles: [:]))
        #expect(try Self.entry(entries, pid: 601)["state"] as? String == "compacting")
        #expect(try Self.entry(entries, pid: 602)["state"] as? String == "some-future-status")
    }

    // MARK: - Write

    static let writeSessions = [
        session(701, "busy", cwd: "/Users/user/Work/git/project-a"),
        session(702, "idle", cwd: "/Users/user/Work/git/project-b"),
    ]
    static let writeTerminals: [Int32: TerminalApp] = [701: ghostty, 702: ghostty]
    static let writeTitles: [Int32: String] = [701: "Build"]

    @Test("write returns true, replaces the file by rename and leaves no temporary file")
    func writeReplacesByRename() throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = SessionsFile.encode(
            snapshot: Self.snapshot(Self.writeSessions, terminals: Self.writeTerminals), titles: Self.writeTitles,
            appPid: Self.appPid, now: Self.now)
        #expect(SessionsFile.write(first, to: dir))
        #expect(try Self.contents(dir) == ["sessions.json"])
        let before = try Self.attributes(dir)

        var changed = Self.writeSessions
        changed[1].status = "waiting"
        let second = SessionsFile.encode(
            snapshot: Self.snapshot(changed, terminals: Self.writeTerminals), titles: Self.writeTitles,
            appPid: Self.appPid, now: Self.now.addingTimeInterval(5))
        #expect(SessionsFile.write(second, to: dir))
        #expect(try Self.contents(dir) == ["sessions.json"])
        let after = try Self.attributes(dir)
        // A rename puts a new file in place; writing into the existing file keeps its inode.
        #expect(after.inode != before.inode)
        let entries = try Self.sessionsArray(Self.readJSON(dir))
        #expect(try Self.entry(entries, pid: 702)["state"] as? String == "waiting")
    }

    @Test("content equal apart from updatedAt is not rewritten; a changed state is (control: always-write fails)")
    func unchangedContentNotRewritten() throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = Self.snapshot(Self.writeSessions, terminals: Self.writeTerminals)

        let first = SessionsFile.encode(snapshot: snapshot, titles: Self.writeTitles, appPid: Self.appPid, now: Self.now)
        #expect(SessionsFile.write(first, to: dir))
        let writtenBytes = try Data(contentsOf: Self.fileURL(dir))

        // Move the modification time into the past so any rewrite shows, whatever the clock's resolution.
        let past = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: Self.fileURL(dir).path)
        let before = try Self.attributes(dir)

        // Same snapshot and titles, later time: only updatedAt differs.
        let same = SessionsFile.encode(
            snapshot: snapshot, titles: Self.writeTitles, appPid: Self.appPid, now: Self.now.addingTimeInterval(30))
        #expect(SessionsFile.write(same, to: dir) == false)
        let unchanged = try Self.attributes(dir)
        #expect(unchanged.modified == before.modified)
        #expect(unchanged.inode == before.inode)
        #expect(try Data(contentsOf: Self.fileURL(dir)) == writtenBytes)
        #expect(try Self.contents(dir) == ["sessions.json"])

        // A changed state is written.
        var changed = Self.writeSessions
        changed[0].status = "idle"
        let next = SessionsFile.encode(
            snapshot: Self.snapshot(changed, terminals: Self.writeTerminals), titles: Self.writeTitles,
            appPid: Self.appPid, now: Self.now.addingTimeInterval(60))
        #expect(SessionsFile.write(next, to: dir))
        #expect(try Self.attributes(dir).modified != past)
        let entries = try Self.sessionsArray(Self.readJSON(dir))
        #expect(try Self.entry(entries, pid: 701)["state"] as? String == "idle")
        #expect(try Self.contents(dir) == ["sessions.json"])
    }
}
