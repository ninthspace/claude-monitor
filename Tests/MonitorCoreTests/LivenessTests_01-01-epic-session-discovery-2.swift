// Independent tests: 01-01-epic-session-discovery Story 2
// "Liveness by pid and process start time" — unit criteria (injected process table).
// Boundary: Liveness.live(decoded: DecodeResult, processes: ProcessTable, previous: [Session],
//   timeZone: TimeZone) -> [Session]
// ProcessTable shape these tests assume:
//   protocol ProcessTable { func process(_ pid: Int32) -> ProcessInfoEntry? }
//   struct ProcessInfoEntry { startTime: Date; comm: String; ttyDevice: Int32?; parentPid: Int32;
//     executablePath: String? } with a memberwise public init in that order.
// Variants of the sample are written to fresh temporary directories; Fixtures/sessions/ is
// read but never changed. Liveness reads no clock, so no clock is frozen.

import Foundation
import Testing

@testable import MonitorCore

/// A process table backed by a dictionary.
private struct S0101Story2Table: ProcessTable {
    var entries: [Int32: ProcessInfoEntry]

    func process(_ pid: Int32) -> ProcessInfoEntry? {
        entries[pid]
    }
}

/// Helpers for the 01-01 Story 2 unit tests. Namespaced so they cannot collide with other files.
private enum S0101Story2 {
    static let london = TimeZone(identifier: "Europe/London")!
    static let newYork = TimeZone(identifier: "America/New_York")!

    static var fixturesSessions: URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
            .appendingPathComponent("sessions", isDirectory: true)
    }

    static let samplePids: [Int32] = [1001, 1002, 1003, 1004, 1005, 1006, 1007]

    /// The instant of a wall-clock time in `zone`.
    static func instant(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int,
        in zone: TimeZone = london
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        return calendar.date(from: components)!
    }

    /// Sample 1001's `procStart`, `Thu Nov 19 09:13:46 2026`, as an instant in Europe/London (GMT).
    static let procStart1001 = "Thu Nov 19 09:13:46 2026"
    static var procStart1001Instant: Date { instant(2026, 11, 19, 9, 13, 46) }

    static func entry(start: Date, comm: String, parentPid: Int32 = 1) -> ProcessInfoEntry {
        ProcessInfoEntry(
            startTime: start, comm: comm, ttyDevice: nil, parentPid: parentPid,
            executablePath: nil)
    }

    static func session(
        _ pid: Int32, procStart: String?, startedAt: Date?, kind: String? = "interactive",
        cwd: String = "/Users/user/Work/git/project-a", name: String? = nil
    ) -> Session {
        Session(
            pid: pid, sessionId: "00000000-0000-4000-8000-" + String(repeating: "0", count: 12 - String(pid).count) + String(pid),
            cwd: cwd, status: "idle", name: name ?? "session-\(pid)", kind: kind,
            procStart: procStart, startedAt: startedAt)
    }

    static func pids(_ sessions: [Session]) -> Set<Int32> {
        Set(sessions.map(\.pid))
    }

    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-01-01-2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func sampleObject(_ pid: Int32) throws -> [String: Any] {
        let data = try Data(contentsOf: fixturesSessions.appendingPathComponent("\(pid).json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Parses a sample `procStart` (C-locale `%c`, spaces collapsed) in `zone`. Used only to build
    /// the injected process table for sample files.
    static func parseSampleProcStart(_ text: String, in zone: TimeZone) -> Date? {
        let collapsed = text.split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: collapsed)
    }
}

@Suite("01-01 Story 2: liveness by pid and process start time")
struct LivenessStory2Tests {
    fileprivate typealias H = S0101Story2

    // MARK: Sample integrity

    @Test("Sample: identity pid + procStart is unique, and each file's pid field matches its name")
    func sampleIdentityIsUnique() throws {
        var identities = Set<String>()
        var pids = Set<Int>()
        for pid in H.samplePids {
            let object = try H.sampleObject(pid)
            let fieldPid = try #require(object["pid"] as? Int)
            let procStart = try #require(object["procStart"] as? String)
            #expect(fieldPid == Int(pid))
            pids.insert(fieldPid)
            identities.insert("\(fieldPid)|\(procStart)")
        }
        #expect(pids.count == H.samplePids.count)
        #expect(identities.count == H.samplePids.count)
    }

    // MARK: Criterion 1

    @Test("A process started 0.9 s after or before its procStart is live (no fallback possible)")
    func withinPointNineSecondsIsLive() {
        let after = H.session(2001, procStart: H.procStart1001, startedAt: nil)
        let before = H.session(2002, procStart: H.procStart1001, startedAt: nil)
        let table = S0101Story2Table(entries: [
            2001: H.entry(start: H.procStart1001Instant.addingTimeInterval(0.9), comm: "node"),
            2002: H.entry(start: H.procStart1001Instant.addingTimeInterval(-0.9), comm: "node"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [after, before]), processes: table, previous: [],
            timeZone: H.london)
        #expect(H.pids(live) == [2001, 2002])
    }

    @Test("A process started 2 s off its procStart with startedAt nil is not live")
    func twoSecondsOffIsNotLive() {
        let later = H.session(2003, procStart: H.procStart1001, startedAt: nil)
        let earlier = H.session(2004, procStart: H.procStart1001, startedAt: nil)
        let table = S0101Story2Table(entries: [
            2003: H.entry(start: H.procStart1001Instant.addingTimeInterval(2), comm: "claude"),
            2004: H.entry(start: H.procStart1001Instant.addingTimeInterval(-2), comm: "claude"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [later, earlier]), processes: table, previous: [],
            timeZone: H.london)
        #expect(live.isEmpty)
    }

    @Test("A pid absent from the process table is not live")
    func absentPidIsNotLive() {
        let dead = H.session(
            2005, procStart: H.procStart1001,
            startedAt: H.procStart1001Instant.addingTimeInterval(5))
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [dead]), processes: S0101Story2Table(entries: [:]),
            previous: [], timeZone: H.london)
        #expect(live.isEmpty)
    }

    @Test("A reused pid (started 1 h after procStart, comm not claude) is not live; pid-only check fails (control)")
    func reusedPidIsNotLive() {
        // startedAt as in sample 1001: 5.574 s after procStart.
        let reused = H.session(
            1001, procStart: H.procStart1001,
            startedAt: Date(timeIntervalSince1970: 1_795_079_631.574))
        let table = S0101Story2Table(entries: [
            1001: H.entry(start: H.procStart1001Instant.addingTimeInterval(3600), comm: "sleep")
        ])
        // Control: the pid is in the table, so a check on the pid alone would return it.
        #expect(table.process(1001) != nil)
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [reused]), processes: table, previous: [],
            timeZone: H.london)
        #expect(live.isEmpty)
    }

    @Test("procStart with a space-padded single-digit day is live; a locale string compare fails it (control)")
    func singleDigitDayIsLive() {
        let procStart = "Thu Nov  5 09:00:00 2026"
        let start = H.instant(2026, 11, 5, 9, 0, 0)
        let session = H.session(2006, procStart: procStart, startedAt: nil)
        let table = S0101Story2Table(entries: [2006: H.entry(start: start, comm: "node")])

        // Control: the string a locale formatter writes for the start differs from procStart.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = H.london
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        #expect(formatter.string(from: start) != procStart)

        let live = Liveness.live(
            decoded: DecodeResult(sessions: [session]), processes: table, previous: [],
            timeZone: H.london)
        #expect(H.pids(live) == [2006])
    }

    @Test("procStart is parsed in the injected time zone, not another")
    func procStartUsesInjectedTimeZone() {
        let session = H.session(2007, procStart: H.procStart1001, startedAt: nil)
        let table = S0101Story2Table(entries: [
            2007: H.entry(start: H.procStart1001Instant, comm: "node")
        ])
        let london = Liveness.live(
            decoded: DecodeResult(sessions: [session]), processes: table, previous: [],
            timeZone: H.london)
        let newYork = Liveness.live(
            decoded: DecodeResult(sessions: [session]), processes: table, previous: [],
            timeZone: H.newYork)
        #expect(H.pids(london) == [2007])
        #expect(newYork.isEmpty)
    }

    @Test("A mixed set of live, dead, reused, single-digit-day and missing-procStart sessions yields exactly the live ones")
    func mixedSetYieldsExactlyTheLiveOnes() {
        let p = H.procStart1001Instant
        let sessions = [
            H.session(3001, procStart: H.procStart1001, startedAt: p.addingTimeInterval(5)),  // live
            H.session(3002, procStart: H.procStart1001, startedAt: p.addingTimeInterval(5)),  // dead
            H.session(3003, procStart: H.procStart1001, startedAt: p.addingTimeInterval(5)),  // reused
            H.session(3004, procStart: "Thu Nov  5 09:00:00 2026", startedAt: nil),  // single-digit day
            H.session(3005, procStart: nil, startedAt: p.addingTimeInterval(5)),  // missing, claude
            H.session(3006, procStart: nil, startedAt: p.addingTimeInterval(5)),  // missing, node
        ]
        let table = S0101Story2Table(entries: [
            3001: H.entry(start: p.addingTimeInterval(0.4), comm: "claude"),
            3003: H.entry(start: p.addingTimeInterval(3600), comm: "bash"),
            3004: H.entry(start: H.instant(2026, 11, 5, 9, 0, 0), comm: "node"),
            3005: H.entry(start: p, comm: "claude"),
            3006: H.entry(start: p, comm: "node"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: sessions), processes: table, previous: [],
            timeZone: H.london)
        #expect(H.pids(live) == [3001, 3004, 3005])
    }

    // MARK: Criterion 2

    @Test("procStart 1 h off (time-zone change), comm claude, start 10 s before startedAt is live")
    func mismatchedProcStartFallsBack() {
        let start = H.procStart1001Instant.addingTimeInterval(3600)
        let session = H.session(
            2101, procStart: H.procStart1001, startedAt: start.addingTimeInterval(10))
        let table = S0101Story2Table(entries: [2101: H.entry(start: start, comm: "claude")])
        // Control: procStart is present and parses, so a fallback only for nil procStart never runs.
        #expect(session.procStart != nil)
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [session]), processes: table, previous: [],
            timeZone: H.london)
        #expect(H.pids(live) == [2101])
    }

    // MARK: Criterion 3

    @Test("nil or unparseable procStart with comm claude, started within 30 s before startedAt, is live")
    func fallbackLiveCases() {
        let startedAt = H.procStart1001Instant
        let sessions = [
            H.session(2201, procStart: nil, startedAt: startedAt),
            H.session(2202, procStart: "not a date", startedAt: startedAt),
            H.session(2203, procStart: nil, startedAt: startedAt),
            H.session(2204, procStart: "", startedAt: startedAt),
        ]
        let table = S0101Story2Table(entries: [
            2201: H.entry(start: startedAt.addingTimeInterval(-10), comm: "claude"),
            2202: H.entry(start: startedAt.addingTimeInterval(-10), comm: "claude"),
            2203: H.entry(start: startedAt.addingTimeInterval(-29), comm: "claude"),
            2204: H.entry(start: startedAt.addingTimeInterval(-0.5), comm: "claude"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: sessions), processes: table, previous: [],
            timeZone: H.london)
        #expect(H.pids(live) == [2201, 2202, 2203, 2204])
    }

    @Test("nil or unparseable procStart is not live when comm is node")
    func fallbackRejectsNode() {
        let startedAt = H.procStart1001Instant
        let sessions = [
            H.session(2211, procStart: nil, startedAt: startedAt),
            H.session(2212, procStart: "not a date", startedAt: startedAt),
        ]
        let table = S0101Story2Table(entries: [
            2211: H.entry(start: startedAt.addingTimeInterval(-10), comm: "node"),
            2212: H.entry(start: startedAt.addingTimeInterval(-10), comm: "node"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: sessions), processes: table, previous: [],
            timeZone: H.london)
        #expect(live.isEmpty)
    }

    @Test("nil or unparseable procStart is not live when the start is 31 s before startedAt")
    func fallbackRejectsThirtyOneSeconds() {
        let startedAt = H.procStart1001Instant
        let sessions = [
            H.session(2221, procStart: nil, startedAt: startedAt),
            H.session(2222, procStart: "not a date", startedAt: startedAt),
        ]
        let table = S0101Story2Table(entries: [
            2221: H.entry(start: startedAt.addingTimeInterval(-31), comm: "claude"),
            2222: H.entry(start: startedAt.addingTimeInterval(-31), comm: "claude"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: sessions), processes: table, previous: [],
            timeZone: H.london)
        #expect(live.isEmpty)
    }

    @Test("nil or unparseable procStart is not live when startedAt is nil too")
    func fallbackRejectsNilStartedAt() {
        let start = H.procStart1001Instant
        let sessions = [
            H.session(2231, procStart: nil, startedAt: nil),
            H.session(2232, procStart: "not a date", startedAt: nil),
        ]
        let table = S0101Story2Table(entries: [
            2231: H.entry(start: start, comm: "claude"),
            2232: H.entry(start: start, comm: "claude"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: sessions), processes: table, previous: [],
            timeZone: H.london)
        #expect(live.isEmpty)
    }

    // MARK: Criterion 4

    @Test("A failing pid with its previous session and the same process stays live for as long as it fails")
    func failingPidKeepsPreviousSession() {
        let previousSession = H.session(
            2301, procStart: H.procStart1001,
            startedAt: H.procStart1001Instant.addingTimeInterval(5))
        let table = S0101Story2Table(entries: [
            2301: H.entry(start: H.procStart1001Instant.addingTimeInterval(0.3), comm: "claude")
        ])
        let decoded = DecodeResult(sessions: [], failures: [2301: "invalid JSON"])

        let first = Liveness.live(
            decoded: decoded, processes: table, previous: [previousSession], timeZone: H.london)
        #expect(first == [previousSession])

        let second = Liveness.live(
            decoded: decoded, processes: table, previous: first, timeZone: H.london)
        #expect(second == [previousSession])

        let third = Liveness.live(
            decoded: decoded, processes: table, previous: second, timeZone: H.london)
        #expect(third == [previousSession])
    }

    @Test("A pid whose file was deleted is dropped though its process is live (control)")
    func deletedFileIsDropped() {
        let previousSession = H.session(
            2302, procStart: H.procStart1001,
            startedAt: H.procStart1001Instant.addingTimeInterval(5))
        let table = S0101Story2Table(entries: [
            2302: H.entry(start: H.procStart1001Instant.addingTimeInterval(0.3), comm: "claude")
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [], failures: [:]), processes: table,
            previous: [previousSession], timeZone: H.london)
        #expect(live.isEmpty)
    }

    @Test("A failing pid whose process is gone is dropped")
    func failingPidWithGoneProcessIsDropped() {
        let previousSession = H.session(
            2303, procStart: H.procStart1001,
            startedAt: H.procStart1001Instant.addingTimeInterval(5))
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [], failures: [2303: "invalid JSON"]),
            processes: S0101Story2Table(entries: [:]), previous: [previousSession],
            timeZone: H.london)
        #expect(live.isEmpty)
    }

    @Test("A failing pid whose process now has a different start time is dropped")
    func failingPidWithReusedProcessIsDropped() {
        let previousSession = H.session(
            2304, procStart: H.procStart1001,
            startedAt: H.procStart1001Instant.addingTimeInterval(5))
        let table = S0101Story2Table(entries: [
            2304: H.entry(start: H.procStart1001Instant.addingTimeInterval(3600), comm: "sleep")
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [], failures: [2304: "invalid JSON"]),
            processes: table, previous: [previousSession], timeZone: H.london)
        #expect(live.isEmpty)
    }

    @Test("Retention keeps a failing pid alongside the sessions that decoded")
    func retentionAlongsideDecodedSessions() {
        let p = H.procStart1001Instant
        let previousFailing = H.session(2305, procStart: H.procStart1001, startedAt: p.addingTimeInterval(5))
        let decodedLive = H.session(2306, procStart: H.procStart1001, startedAt: p.addingTimeInterval(5))
        let table = S0101Story2Table(entries: [
            2305: H.entry(start: p, comm: "claude"),
            2306: H.entry(start: p, comm: "claude"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [decodedLive], failures: [2305: "missing status"]),
            processes: table, previous: [previousFailing], timeZone: H.london)
        #expect(H.pids(live) == [2305, 2306])
    }

    // MARK: Criterion 5

    @Test("A live background session added to a copy of the fixtures is returned; a kind == interactive filter fails it (control)")
    func backgroundSessionIsReturned() throws {
        let dir = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for pid in H.samplePids {
            try FileManager.default.copyItem(
                at: H.fixturesSessions.appendingPathComponent("\(pid).json"),
                to: dir.appendingPathComponent("\(pid).json"))
        }
        var background = try H.sampleObject(1001)
        background["pid"] = 1008
        background["sessionId"] = "00000000-0000-4000-8000-000000000008"
        background["kind"] = "background"
        background["procStart"] = "Fri Nov 20 08:00:00 2026"
        try JSONSerialization.data(withJSONObject: background, options: [.sortedKeys])
            .write(to: dir.appendingPathComponent("1008.json"))

        let decoded = SessionDecoder.decode(directory: dir)
        #expect(decoded.sessions.count == 8)

        // Every process is running and started at its file's procStart.
        var entries: [Int32: ProcessInfoEntry] = [:]
        for session in decoded.sessions {
            let procStart = try #require(session.procStart)
            let start = try #require(H.parseSampleProcStart(procStart, in: H.london))
            entries[session.pid] = H.entry(start: start.addingTimeInterval(0.5), comm: "claude")
        }
        let live = Liveness.live(
            decoded: decoded, processes: S0101Story2Table(entries: entries), previous: [],
            timeZone: H.london)

        // Floor: every sample pid and the background pid.
        #expect(H.pids(live) == Set(H.samplePids + [1008]))
        let returned = try #require(live.first { $0.pid == 1008 })
        #expect(returned.kind == "background")
    }

    // MARK: Identity (pid + procStart)

    @Test("Distinct pids sharing cwd, name, procStart and startedAt are all live; a check keyed on any of them fails it (control)")
    func distinctPidsSharingAttributesAreAllLive() {
        let p = H.procStart1001Instant
        let a = H.session(2401, procStart: H.procStart1001, startedAt: p.addingTimeInterval(5), name: "same")
        let b = H.session(2402, procStart: H.procStart1001, startedAt: p.addingTimeInterval(5), name: "same")
        let table = S0101Story2Table(entries: [
            2401: H.entry(start: p, comm: "claude"),
            2402: H.entry(start: p, comm: "claude"),
        ])
        let live = Liveness.live(
            decoded: DecodeResult(sessions: [a, b]), processes: table, previous: [],
            timeZone: H.london)
        #expect(H.pids(live) == [2401, 2402])
        #expect(live.count == 2)
    }

    @Test("A repeated sweep over the same inputs, with the last result as previous, changes nothing")
    func repeatedSweepChangesNothing() {
        let p = H.procStart1001Instant
        let sessions = [
            H.session(2501, procStart: H.procStart1001, startedAt: p.addingTimeInterval(5)),
            H.session(2502, procStart: nil, startedAt: p.addingTimeInterval(5)),
        ]
        let table = S0101Story2Table(entries: [
            2501: H.entry(start: p, comm: "claude"),
            2502: H.entry(start: p, comm: "claude"),
        ])
        let decoded = DecodeResult(sessions: sessions)
        let first = Liveness.live(
            decoded: decoded, processes: table, previous: [], timeZone: H.london)
        let second = Liveness.live(
            decoded: decoded, processes: table, previous: first, timeZone: H.london)
        #expect(H.pids(first) == [2501, 2502])
        #expect(first.count == 2)
        #expect(Set(second.map(\.pid)) == H.pids(first))
        #expect(second.count == first.count)
    }
}
