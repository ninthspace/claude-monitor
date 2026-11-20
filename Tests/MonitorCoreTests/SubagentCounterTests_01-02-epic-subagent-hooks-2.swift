// Independent tests: 01-02-epic-subagent-hooks Story 2
// "Subagent count per session" — unit criteria.
// Boundary: SubagentCounter.counts(store:live:startTimes:installed:installedAt:now:stat:)
//   -> [String: SubagentCount], keyed by sessionId, and SubagentCounter.cleanup(store:live:now:),
//   both in MonitorCore.
// Readings these tests take:
//   - `stat` is the seam for transcript modification times. Entry modification times are set on
//     the real files with FileManager.setAttributes AND returned by the injected `stat` (which
//     falls back to the real filesystem for any path it was not told about), so the tests hold
//     whether the counter reads entry ages through `stat` or from the filesystem.
//   - An entry's transcript path is its file content (UTF-8). "No readable transcript path" is
//     tested both as an empty entry and as a path `stat` cannot read.
//   - Criterion 2's "excluded with a reason" is read through a companion with the same inputs as
//     `counts`:
//       SubagentCounter.classify(store:live:startTimes:installed:installedAt:now:stat:)
//         -> [String: [EntryDecision]]   // keyed by sessionId
//     where each EntryDecision has `name: String` (the entry's file name) and `reason: String?`
//     (nil when counted, a non-empty reason when excluded). Only those two members are read.
//     `.tmp-*` files are not entries: they may be omitted from the decisions, and when listed
//     they must be excluded.
//   - A session whose count is `.unknown` may be absent from the result (RowModel reads an absent
//     key as `.unknown`); a `.count` must be present.
//   - `cleanup` reads a session directory's own modification time; the entries inside it are
//     given the same time, so a reading of "untouched" over the entries agrees.
// Samples: Fixtures/sessions/ (live sessions, start times from `startedAt`) and Fixtures/hooks/
// (session and agent ids, transcript-path layout). Neither is changed. The clock is frozen at the
// samples' date, 2026-11-20T09:30:00Z.

import Foundation
import Testing

@testable import MonitorCore

/// Helpers for the 01-02 Story 2 unit tests. Namespaced so they cannot collide with other files.
enum S0102Story2 {
    /// 2026-11-20T09:30:00Z, the date of the samples.
    static let now = Date(timeIntervalSince1970: 1_795_167_000)
    static let minute: TimeInterval = 60

    static var fixtures: URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    }

    static func hookObjects(_ name: String) throws -> [[String: Any]] {
        let text = try String(
            contentsOf: fixtures.appendingPathComponent("hooks/\(name)"), encoding: .utf8)
        return try text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { line in
                try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            }
    }

    static func sessionObjects() throws -> [[String: Any]] {
        let dir = fixtures.appendingPathComponent("sessions", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".json") }.sorted()
        return try names.map { name in
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    /// The sample's hook session id and its main transcript path.
    static func hookSession() throws -> (id: String, transcript: String, cwd: String) {
        let start = try #require(try hookObjects("start.jsonl").first)
        return (
            try #require(start["session_id"] as? String),
            try #require(start["transcript_path"] as? String),
            try #require(start["cwd"] as? String)
        )
    }

    /// The agent transcript path for `agent` in `session`, in the sample's layout:
    /// `<dirname(transcript_path)>/<session_id>/subagents/agent-<agent_id>.jsonl`.
    static func agentTranscript(mainTranscript: String, session: String, agent: String) -> String {
        "\((mainTranscript as NSString).deletingLastPathComponent)/\(session)/subagents/agent-\(agent).jsonl"
    }

    /// An agent id in the sample's form (`a` + 16 digits).
    static func agentID(_ n: Int) -> String { String(format: "a%016d", n) }

    /// The live sessions of the sample, with their process start times (from `startedAt`).
    static func sampleSessions() throws -> (sessions: [Session], startTimes: [Int32: Date]) {
        let dir = fixtures.appendingPathComponent("sessions", isDirectory: true)
        let decoded = SessionDecoder.decode(directory: dir)
        #expect(decoded.failures.isEmpty)
        let sessions = decoded.sessions.sorted { $0.pid < $1.pid }
        var startTimes: [Int32: Date] = [:]
        for session in sessions {
            guard let startedAt = session.startedAt else {
                Issue.record("session \(session.pid) in the sample has no startedAt")
                continue
            }
            startTimes[session.pid] = startedAt
        }
        return (sessions, startTimes)
    }

    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-01-02-2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func setMTime(_ url: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    static func realMTime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    /// Writes an entry file holding `content` and sets its modification time to `mtime`.
    @discardableResult
    static func writeEntry(_ dir: URL, _ name: String, content: String, mtime: Date) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        try setMTime(url, mtime)
        return url
    }

    /// Every path under `root`, relative to it, mapped to its bytes (nil for a directory).
    static func snapshot(_ root: URL) -> [String: Data?] {
        let fm = FileManager.default
        guard let paths = try? fm.subpathsOfDirectory(atPath: root.path) else { return [:] }
        var result: [String: Data?] = [:]
        for path in paths {
            let full = root.appendingPathComponent(path).path
            var isDir: ObjCBool = false
            _ = fm.fileExists(atPath: full, isDirectory: &isDir)
            result[path] = isDir.boolValue ? Data?.none : fm.contents(atPath: full)
        }
        return result
    }

    static func names(_ dir: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// The criterion-1 store: one live session holding the ten files the criterion lists.
    struct MixedStore {
        var root: URL
        var store: URL
        var sessionDir: URL
        var session: Session
        var startTimes: [Int32: Date]
        var installedAt: Date
        /// Transcript (and entry) path → modification time the injected `stat` returns.
        var times: [String: Date]
        /// The names the criterion says are counted.
        var counted: Set<String>
        /// Every file name written, `.tmp-` file included.
        var all: Set<String>
        var tempName: String

        func stat(_ url: URL) -> Date? {
            times[S0102Story2.key(url)] ?? S0102Story2.realMTime(url)
        }

        func counts() -> [String: SubagentCount] {
            SubagentCounter.counts(
                store: store, live: [session], startTimes: startTimes, installed: true,
                installedAt: installedAt, now: S0102Story2.now, stat: { self.stat($0) })
        }
    }

    static func mixedStore() throws -> MixedStore {
        let root = try makeTempDir()
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let sample = try hookSession()
        let sessionDir = store.appendingPathComponent(sample.id, isDirectory: true)
        let session = Session(
            pid: 1008, sessionId: sample.id, cwd: sample.cwd, status: "busy",
            startedAt: now.addingTimeInterval(-2 * 3600))
        var times: [String: Date] = [:]
        var counted: Set<String> = []
        var all: Set<String> = []

        /// Writes an entry whose transcript `stat` reports as modified at `transcript`
        /// (nil: `stat` cannot read it), or an empty entry when `path` is false.
        func entry(
            _ n: Int, stopped: Bool, mtime: Date, transcript: Date?, path: Bool = true,
            isCounted: Bool
        ) throws {
            let agent = agentID(n)
            let name = stopped ? agent + HookHandler.stoppedSuffix : agent
            let transcriptPath = agentTranscript(
                mainTranscript: sample.transcript, session: sample.id, agent: agent)
            let url = try writeEntry(
                sessionDir, name, content: path ? transcriptPath : "", mtime: mtime)
            times[key(url)] = mtime
            if let transcript {
                times[key(URL(fileURLWithPath: transcriptPath))] = transcript
            }
            all.insert(name)
            if isCounted { counted.insert(name) }
        }

        // Two un-stopped entries 1 min old (counted).
        try entry(1, stopped: false, mtime: now - 1 * minute, transcript: now - 1 * minute, isCounted: true)
        try entry(2, stopped: false, mtime: now - 1 * minute, transcript: now - 1 * minute, isCounted: true)
        // Un-stopped, 31 min old, transcript modified 1 min ago (counted).
        try entry(3, stopped: false, mtime: now - 31 * minute, transcript: now - 1 * minute, isCounted: true)
        // Un-stopped, 5 min old, no readable transcript path: an empty entry (counted).
        try entry(4, stopped: false, mtime: now - 5 * minute, transcript: nil, path: false, isCounted: true)
        // Stopped 20 s ago, transcript modified 5 s ago (counted).
        try entry(5, stopped: true, mtime: now - 20, transcript: now - 5, isCounted: true)
        // Stopped 5 s ago, transcript last modified 8 s ago, before its stop (not counted).
        try entry(6, stopped: true, mtime: now - 5, transcript: now - 8, isCounted: false)
        // Stopped 60 s ago, transcript modified 15 s ago, after its stop (not counted).
        try entry(7, stopped: true, mtime: now - 60, transcript: now - 15, isCounted: false)
        // Un-stopped, 31 min old, transcript untouched for 31 min (not counted).
        try entry(8, stopped: false, mtime: now - 31 * minute, transcript: now - 31 * minute, isCounted: false)
        // 31 min old, its transcript path not readable by `stat` (not counted).
        try entry(9, stopped: false, mtime: now - 31 * minute, transcript: nil, isCounted: false)

        // A `.tmp-` file holding a fresh transcript path (not counted).
        let tempName = "\(HookHandler.tempPrefix)4242-\(UUID().uuidString)"
        let tempTranscript = agentTranscript(
            mainTranscript: sample.transcript, session: sample.id, agent: agentID(10))
        let tempURL = try writeEntry(sessionDir, tempName, content: tempTranscript, mtime: now)
        times[key(tempURL)] = now
        times[key(URL(fileURLWithPath: tempTranscript))] = now - 1
        all.insert(tempName)

        return MixedStore(
            root: root, store: store, sessionDir: sessionDir, session: session,
            startTimes: [1008: now.addingTimeInterval(-2 * 3600)],
            installedAt: now.addingTimeInterval(-24 * 3600),
            times: times, counted: counted, all: all, tempName: tempName)
    }
}

@Suite("01-02 Story 2: subagent count per session")
struct SubagentCounterStory2Tests {
    typealias H = S0102Story2

    // MARK: The samples

    @Test("Sample identities are unique: sessions by pid + procStart (and by sessionId, the count's key); hook Starts by session_id + agent_id")
    func sampleIdentitiesAreUnique() throws {
        let sessions = try H.sessionObjects()
        #expect(sessions.count == 7)
        let sessionKeys = try sessions.map { o in
            "\(try #require(o["pid"] as? Int))|\(try #require(o["procStart"] as? String))"
        }
        #expect(Set(sessionKeys).count == sessionKeys.count)
        let sessionIds = try sessions.map { try #require($0["sessionId"] as? String) }
        #expect(Set(sessionIds).count == sessionIds.count)

        let starts = try H.hookObjects("start.jsonl")
        let startKeys = try starts.map { o in
            "\(try #require(o["session_id"] as? String))|\(try #require(o["agent_id"] as? String))"
        }
        #expect(starts.count == 2)
        #expect(Set(startKeys).count == startKeys.count)
    }

    // MARK: Criterion 1

    @Test("Count is 5 over running, 31-min-old-but-active, path-less, stopped-then-continued, stopped, late-continued, stale, stale path-less and .tmp- files")
    func countOverMixedStore() throws {
        let fixture = try H.mixedStore()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        #expect(fixture.counted.count == 5)
        #expect(H.names(fixture.sessionDir) == fixture.all)

        let counts = fixture.counts()
        // A counter that drops every entry older than 30 min gives 4 (entry 3 lost);
        // one with no 10 s limit gives 6 (entry 7 kept).
        #expect(counts[fixture.session.sessionId] == .count(5))
    }

    // MARK: Criterion 2

    @Test("Every entry read is counted or excluded with a reason, the two summing to the entries in the directory; a second call returns the same counts")
    func everyEntryCountedOrExcluded() throws {
        let fixture = try H.mixedStore()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let decisionsBySession = SubagentCounter.classify(
            store: fixture.store, live: [fixture.session], startTimes: fixture.startTimes,
            installed: true, installedAt: fixture.installedAt, now: H.now,
            stat: { fixture.stat($0) })
        let decisions = try #require(decisionsBySession[fixture.session.sessionId])

        let entries = H.names(fixture.sessionDir).filter { !$0.hasPrefix(HookHandler.tempPrefix) }
        #expect(entries.count == 9)

        // `.tmp-` files are not entries; listed, they must be excluded.
        for decision in decisions where decision.name.hasPrefix(HookHandler.tempPrefix) {
            #expect(decision.reason != nil, "\(decision.name) counted")
        }
        let entryDecisions = decisions.filter { !$0.name.hasPrefix(HookHandler.tempPrefix) }
        let decided = entryDecisions.map(\.name)
        #expect(decided.count == Set(decided).count, "an entry decided more than once")
        #expect(Set(decided) == entries)

        let countedNames = Set(entryDecisions.filter { $0.reason == nil }.map(\.name))
        let excluded = entryDecisions.filter { $0.reason != nil }
        #expect(countedNames.count + excluded.count == entries.count)
        #expect(countedNames == fixture.counted)
        for decision in excluded {
            #expect(!(decision.reason ?? "").isEmpty, "\(decision.name) excluded with no reason")
        }

        let first = fixture.counts()
        let second = fixture.counts()
        #expect(first[fixture.session.sessionId] == .count(countedNames.count))
        #expect(second == first)
    }

    // MARK: Criterion 3

    @Test("Installed: sessions started after installedAt show 0 with no or an empty directory and their count with entries; one started before shows unknown until its directory exists. Not installed: every session unknown (control)")
    func installedAndStartTimes() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let (sessions, startTimes) = try H.sampleSessions()
        let sample = try H.hookSession()
        func session(_ pid: Int32) throws -> Session {
            try #require(sessions.first { $0.pid == pid })
        }
        // 2026-11-18T09:40:00Z: 1001, 1004, 1007 started after it; 1002 before.
        let installedAt = Date(timeIntervalSince1970: 1_795_050_000)
        let afterNoDir = try session(1001)
        let afterEmptyDir = try session(1004)
        let afterEntries = try session(1007)
        let before = try session(1002)
        #expect(try #require(startTimes[afterNoDir.pid]) > installedAt)
        #expect(try #require(startTimes[afterEmptyDir.pid]) > installedAt)
        #expect(try #require(startTimes[afterEntries.pid]) > installedAt)
        #expect(try #require(startTimes[before.pid]) < installedAt)
        let live = [afterNoDir, afterEmptyDir, afterEntries, before]

        var times: [String: Date] = [:]
        func running(_ session: Session, _ n: Int) throws {
            let agent = H.agentID(n)
            let transcript = H.agentTranscript(
                mainTranscript: sample.transcript, session: session.sessionId, agent: agent)
            let url = try H.writeEntry(
                store.appendingPathComponent(session.sessionId, isDirectory: true), agent,
                content: transcript, mtime: H.now - H.minute)
            times[H.key(url)] = H.now - H.minute
            times[H.key(URL(fileURLWithPath: transcript))] = H.now - H.minute
        }
        try FileManager.default.createDirectory(
            at: store.appendingPathComponent(afterEmptyDir.sessionId, isDirectory: true),
            withIntermediateDirectories: true)
        try running(afterEntries, 1)
        try running(afterEntries, 2)

        func counts(installed: Bool) -> [String: SubagentCount] {
            let t = times
            return SubagentCounter.counts(
                store: store, live: live, startTimes: startTimes, installed: installed,
                installedAt: installedAt, now: H.now,
                stat: { t[H.key($0)] ?? H.realMTime($0) })
        }

        let first = counts(installed: true)
        #expect(first[afterNoDir.sessionId] == .count(0))
        #expect(first[afterEmptyDir.sessionId] == .count(0))
        #expect(first[afterEntries.sessionId] == .count(2))
        #expect((first[before.sessionId] ?? .unknown) == .unknown)

        // A hook fires for the session started before install: its directory now exists.
        try running(before, 3)
        let second = counts(installed: true)
        #expect(second[before.sessionId] == .count(1))
        #expect(second[afterEntries.sessionId] == .count(2))

        // Control: the same store, installedAt set and directories present, hooks not installed.
        let notInstalled = counts(installed: false)
        for session in live {
            #expect(
                (notInstalled[session.sessionId] ?? .unknown) == .unknown,
                "\(session.pid) shows \(String(describing: notInstalled[session.sessionId]))")
        }
    }

    // MARK: Criterion 4

    @Test("counts deletes nothing: every entry, stale ones included, and every session directory exist after the call")
    func countsDeletesNothing() throws {
        let fixture = try H.mixedStore()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // A session directory no live session owns, untouched for 11 min.
        let orphan = fixture.store.appendingPathComponent(
            "00000000-0000-4000-8000-000000000099", isDirectory: true)
        let orphanEntry = try H.writeEntry(
            orphan, H.agentID(1), content: "", mtime: H.now - 11 * H.minute)
        try H.setMTime(orphan, H.now - 11 * H.minute)
        let before = H.snapshot(fixture.store)

        _ = fixture.counts()

        #expect(H.snapshot(fixture.store) == before)
        // Floor: the stale and excluded entries by name.
        for n in [6, 7] {
            #expect(H.exists(fixture.sessionDir.appendingPathComponent(H.agentID(n) + HookHandler.stoppedSuffix)))
        }
        for n in [8, 9] {
            #expect(H.exists(fixture.sessionDir.appendingPathComponent(H.agentID(n))))
        }
        #expect(H.exists(fixture.sessionDir.appendingPathComponent(fixture.tempName)))
        #expect(H.exists(orphanEntry))
        #expect(H.names(fixture.sessionDir) == fixture.all)
    }

    // MARK: Criterion 5

    @Test("cleanup deletes a directory untouched 11 min with no live session; keeps one untouched 11 min whose session is live (control) and one created 1 s earlier with no session (control)")
    func cleanupDeletesOnlyOldOrphans() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let (sessions, _) = try H.sampleSessions()
        let liveSession = try #require(sessions.first)

        func directory(_ sessionId: String, age: TimeInterval) throws -> URL {
            let dir = store.appendingPathComponent(sessionId, isDirectory: true)
            try H.writeEntry(dir, H.agentID(1), content: "", mtime: H.now - age)
            try H.setMTime(dir, H.now - age)
            return dir
        }
        let orphanOld = try directory("00000000-0000-4000-8000-000000000098", age: 11 * H.minute)
        let liveOld = try directory(liveSession.sessionId, age: 11 * H.minute)
        let orphanNew = try directory("00000000-0000-4000-8000-000000000097", age: 1)

        SubagentCounter.cleanup(store: store, live: sessions, now: H.now)

        #expect(!H.exists(orphanOld))
        #expect(H.exists(liveOld), "deleted on age alone")
        #expect(H.exists(liveOld.appendingPathComponent(H.agentID(1))))
        #expect(H.exists(orphanNew), "deleted on mismatch alone")
        #expect(H.exists(orphanNew.appendingPathComponent(H.agentID(1))))
        #expect(H.names(store) == [liveSession.sessionId, "00000000-0000-4000-8000-000000000097"])
    }
}
