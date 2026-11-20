// Independent tests: 01-02-epic-subagent-hooks Story 1
// "Hook subcommand writes the subagent store" — unit criteria.
// Boundary: HookHandler.handle(stdin: Data, store: URL, now: Date) -> HookOutcome in MonitorCore.
// HookOutcome shape these tests assume:
//   public enum HookOutcome: Equatable {
//       case created, replaced, stopped, removedSession, ignored(String)
//   }
// Ignored reasons are checked by case only, except the Stop-with-no-entry reason, whose text
// the story names: "no entry".
// Stored state read: files under <store>/<session_id>/, identity session_id + agent_id.
// Payloads come from Fixtures/hooks/ (start.jsonl, stop.jsonl, end.jsonl), which are read but
// never changed; variants are built in memory from those records. The sample holds no dates;
// `now` is injected as fixed instants.

import Foundation
import Testing

@testable import MonitorCore

/// Helpers for the 01-02 Story 1 unit tests. Namespaced so they cannot collide with other files.
enum S0102Story1 {
    static let fixtureSession = "00000000-0000-4000-8000-000000000008"
    static let otherSession = "00000000-0000-4000-8000-000000000009"
    static let agent1 = "a0000000000000001"
    static let agent2 = "a0000000000000002"

    /// 2026-01-01T00:00:00Z.
    static let t0 = Date(timeIntervalSince1970: 1_767_225_600)

    static var fixturesHooks: URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
            .appendingPathComponent("hooks", isDirectory: true)
    }

    /// The non-empty lines of a sample file, as raw payload bytes.
    static func lines(_ name: String) throws -> [Data] {
        let text = try String(contentsOf: fixturesHooks.appendingPathComponent(name), encoding: .utf8)
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { Data($0.utf8) }
    }

    static func objects(_ name: String) throws -> [[String: Any]] {
        try lines(name).map { line in
            try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
        }
    }

    /// `object` with `changes` applied (NSNull removes the key), serialised as one payload.
    static func payload(_ object: [String: Any], _ changes: [String: Any] = [:]) throws -> Data {
        var object = object
        for (key, value) in changes {
            if value is NSNull {
                object.removeValue(forKey: key)
            } else {
                object[key] = value
            }
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// The transcript path a Start for `object` must store:
    /// `<dirname(transcript_path)>/<session_id>/subagents/agent-<agent_id>.jsonl`.
    static func expectedTranscriptPath(_ object: [String: Any]) throws -> String {
        let transcript = try #require(object["transcript_path"] as? String)
        let session = try #require(object["session_id"] as? String)
        let agent = try #require(object["agent_id"] as? String)
        let dir = (transcript as NSString).deletingLastPathComponent
        return "\(dir)/\(session)/subagents/agent-\(agent).jsonl"
    }

    /// A fresh temporary directory, created.
    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-01-02-1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The outcome's case name, and its reason when ignored.
    static func kind(_ outcome: HookOutcome) -> String {
        if case .created = outcome { return "created" }
        if case .replaced = outcome { return "replaced" }
        if case .stopped = outcome { return "stopped" }
        if case .removedSession = outcome { return "removedSession" }
        if case .ignored = outcome { return "ignored" }
        return "unknown"
    }

    static func isIgnored(_ outcome: HookOutcome) -> Bool {
        kind(outcome) == "ignored"
    }

    static func isNoEntry(_ outcome: HookOutcome) -> Bool {
        if case .ignored(let reason) = outcome { return "\(reason)" == "no entry" }
        return false
    }

    /// Every path under `root` (hidden files included), relative to it, mapped to the file's
    /// bytes, or to nil for a directory.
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

    /// The names directly inside `dir` (hidden files included), or nil when it does not exist.
    static func names(_ dir: URL) -> Set<String>? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return nil
        }
        return Set(names)
    }

    /// Every path under `root` whose last component starts with `.tmp-`.
    static func tempFiles(_ root: URL) -> [String] {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []
        return paths.filter { ($0 as NSString).lastPathComponent.hasPrefix(".tmp-") }
    }

    static func content(_ file: URL) -> String? {
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func mtime(_ file: URL) throws -> Date {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        return try #require(attributes[.modificationDate] as? Date)
    }

    /// One payload of each ignored kind, built from the sample records. `label` names the kind.
    static func ignoredKinds() throws -> [(label: String, data: Data)] {
        let start = try objects("start.jsonl")[0]
        let stop = try objects("stop.jsonl")[0]
        var kinds: [(label: String, data: Data)] = [
            ("Stop with no entry", try payload(stop, ["agent_id": "a0000000000000009"])),
            ("Start with empty agent_type", try payload(start, ["agent_id": "a0000000000000003", "agent_type": ""])),
            ("Start with absent agent_type", try payload(start, ["agent_id": "a0000000000000004", "agent_type": NSNull()])),
            ("unknown event", try payload(start, ["agent_id": "a0000000000000005", "hook_event_name": "PreToolUse"])),
            ("malformed JSON", Data("{\"session_id\": \"00000000-0000-4000-8000-000000000008\", \"hook_".utf8)),
        ]
        let bad: [(String, Any)] = [
            ("missing", NSNull()), ("empty", ""), ("containing /", "x/y"), ("containing ..", ".."),
        ]
        for (name, value) in bad {
            kinds.append(("Start with session_id \(name)", try payload(start, ["session_id": value])))
        }
        for (name, value) in bad {
            kinds.append(("Start with agent_id \(name)", try payload(start, ["agent_id": value])))
        }
        return kinds
    }
}

@Suite("01-02 Story 1: hook handler writes the subagent store")
struct HookHandlerStory1Tests {
    typealias H = S0102Story1

    // MARK: The sample

    @Test("Sample identities are unique: one Start per session_id + agent_id, one Stop per session_id + agent_id + stop_hook_active, one SessionEnd per session_id")
    func sampleIdentitiesAreUnique() throws {
        let starts = try H.objects("start.jsonl")
        let startKeys = try starts.map { o in
            "\(try #require(o["session_id"] as? String))|\(try #require(o["agent_id"] as? String))"
        }
        #expect(starts.count == 2)
        #expect(Set(startKeys).count == startKeys.count)
        #expect(starts.allSatisfy { $0["hook_event_name"] as? String == "SubagentStart" })

        // The capture holds two Stops per agent, the second with stop_hook_active true (AD3).
        let stops = try H.objects("stop.jsonl")
        let stopKeys = try stops.map { o in
            "\(try #require(o["session_id"] as? String))|\(try #require(o["agent_id"] as? String))|\(try #require(o["stop_hook_active"] as? Bool))"
        }
        #expect(stops.count == 4)
        #expect(Set(stopKeys).count == stopKeys.count)
        #expect(stops.allSatisfy { $0["hook_event_name"] as? String == "SubagentStop" })

        let ends = try H.objects("end.jsonl")
        let endKeys = try ends.map { try #require($0["session_id"] as? String) }
        #expect(Set(endKeys).count == endKeys.count)
        #expect(ends.allSatisfy { $0["hook_event_name"] as? String == "SessionEnd" })
    }

    // MARK: Criterion 1

    @Test("Replaying start.jsonl then stop.jsonl leaves exactly the two .stopped entries holding each agent's transcript path; outcomes created, created, stopped, stopped, ignored(no entry), ignored(no entry)")
    func replayFixtures() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)

        var outcomes: [HookOutcome] = []
        for line in try H.lines("start.jsonl") + H.lines("stop.jsonl") {
            outcomes.append(HookHandler.handle(stdin: line, store: store, now: H.t0))
        }

        #expect(outcomes.map(H.kind) == ["created", "created", "stopped", "stopped", "ignored", "ignored"])
        #expect(outcomes.count == 6 && H.isNoEntry(outcomes[4]) && H.isNoEntry(outcomes[5]))

        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)
        #expect(H.names(store) == [H.fixtureSession])
        #expect(H.names(sessionDir) == ["\(H.agent1).stopped", "\(H.agent2).stopped"])

        let starts = try H.objects("start.jsonl")
        let stops = try H.objects("stop.jsonl")
        for agent in [H.agent1, H.agent2] {
            let start = try #require(starts.first { $0["agent_id"] as? String == agent })
            let expected = try H.expectedTranscriptPath(start)
            for stop in stops where stop["agent_id"] as? String == agent {
                #expect(stop["agent_transcript_path"] as? String == expected)
            }
            #expect(H.content(sessionDir.appendingPathComponent("\(agent).stopped")) == expected)
        }
        #expect(H.tempFiles(root).isEmpty)
    }

    // MARK: Criterion 2

    @Test("SubagentStop renames <agent_id> to <agent_id>.stopped and sets its modification time to now, not the Start time")
    func stopSetsModificationTimeToNow() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)
        let startNow = H.t0
        let stopNow = H.t0.addingTimeInterval(3600)

        let start = try H.lines("start.jsonl")[0]
        #expect(H.kind(HookHandler.handle(stdin: start, store: store, now: startNow)) == "created")
        let entry = sessionDir.appendingPathComponent(H.agent1)
        let startMtime = try H.mtime(entry)

        let stop = try H.lines("stop.jsonl")[0]
        #expect(H.kind(HookHandler.handle(stdin: stop, store: store, now: stopNow)) == "stopped")

        let stopped = sessionDir.appendingPathComponent("\(H.agent1).stopped")
        #expect(!FileManager.default.fileExists(atPath: entry.path))
        #expect(H.names(sessionDir) == ["\(H.agent1).stopped"])
        let expected = try H.expectedTranscriptPath(H.objects("start.jsonl")[0])
        #expect(H.content(stopped) == expected)
        let stoppedMtime = try H.mtime(stopped)
        #expect(abs(stoppedMtime.timeIntervalSince(stopNow)) < 0.001)
        // Control: a hook that only renames keeps the Start file's time.
        #expect(abs(stoppedMtime.timeIntervalSince(startMtime)) > 1)
        #expect(H.tempFiles(root).isEmpty)
    }

    // MARK: Criterion 3

    @Test("SubagentStart for an agent with an existing .stopped entry removes it and writes <agent_id> (created), one entry for that agent")
    func startAfterStopWritesFreshEntry() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)
        let start = try H.lines("start.jsonl")[0]
        let stop = try H.lines("stop.jsonl")[0]

        _ = HookHandler.handle(stdin: start, store: store, now: H.t0)
        _ = HookHandler.handle(stdin: stop, store: store, now: H.t0.addingTimeInterval(60))
        #expect(H.names(sessionDir) == ["\(H.agent1).stopped"])

        let again = HookHandler.handle(stdin: start, store: store, now: H.t0.addingTimeInterval(120))
        #expect(H.kind(again) == "created")
        #expect(H.names(sessionDir) == [H.agent1])
        let expected = try H.expectedTranscriptPath(H.objects("start.jsonl")[0])
        #expect(H.content(sessionDir.appendingPathComponent(H.agent1)) == expected)
        #expect(H.tempFiles(root).isEmpty)
    }

    // MARK: Criterion 4

    @Test("Two Starts with distinct agent_id and identical session_id, agent_type, cwd and prompt_id leave two entries (control: a store keyed on anything but agent_id)")
    func distinctAgentsSharingEverythingElse() throws {
        let starts = try H.objects("start.jsonl")
        // The sample's two Starts share every non-identity value the code could key on.
        for key in ["session_id", "agent_type", "cwd", "prompt_id", "transcript_path", "hook_event_name"] {
            #expect("\(starts[0][key] ?? "")" == "\(starts[1][key] ?? "")", "sample differs on \(key)")
        }
        #expect(starts[0]["agent_id"] as? String != starts[1]["agent_id"] as? String)

        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)

        let outcomes = try H.lines("start.jsonl").map {
            HookHandler.handle(stdin: $0, store: store, now: H.t0)
        }
        #expect(outcomes.map(H.kind) == ["created", "created"])
        #expect(H.names(sessionDir) == [H.agent1, H.agent2])
        let expected1 = try H.expectedTranscriptPath(starts[0])
        let expected2 = try H.expectedTranscriptPath(starts[1])
        #expect(H.content(sessionDir.appendingPathComponent(H.agent1)) == expected1)
        #expect(H.content(sessionDir.appendingPathComponent(H.agent2)) == expected2)
        #expect(H.tempFiles(root).isEmpty)
    }

    // MARK: Criterion 5

    @Test("The same Start twice leaves one entry with the same content, second outcome replaced (control: a store that appends on repeat)")
    func sameStartTwice() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)
        let start = try H.lines("start.jsonl")[0]

        #expect(H.kind(HookHandler.handle(stdin: start, store: store, now: H.t0)) == "created")
        let first = H.snapshot(store)
        #expect(H.kind(HookHandler.handle(stdin: start, store: store, now: H.t0.addingTimeInterval(5))) == "replaced")

        #expect(H.names(sessionDir) == [H.agent1])
        #expect(H.snapshot(store) == first)
        let expected = try H.expectedTranscriptPath(H.objects("start.jsonl")[0])
        #expect(H.content(sessionDir.appendingPathComponent(H.agent1)) == expected)
        #expect(H.tempFiles(root).isEmpty)
    }

    @Test("The same Stop twice leaves one .stopped entry, second outcome ignored(no entry) (control: a store that appends on repeat)")
    func sameStopTwice() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)
        let start = try H.lines("start.jsonl")[0]
        let stop = try H.lines("stop.jsonl")[0]

        _ = HookHandler.handle(stdin: start, store: store, now: H.t0)
        #expect(H.kind(HookHandler.handle(stdin: stop, store: store, now: H.t0.addingTimeInterval(10))) == "stopped")
        let first = H.snapshot(store)
        let second = HookHandler.handle(stdin: stop, store: store, now: H.t0.addingTimeInterval(20))
        #expect(H.isNoEntry(second))

        #expect(H.names(sessionDir) == ["\(H.agent1).stopped"])
        #expect(H.snapshot(store) == first)
        #expect(H.tempFiles(root).isEmpty)
    }

    // MARK: Criterion 6

    @Test("Each ignored kind returns ignored and leaves the store byte-identical")
    func ignoredPayloadsLeaveStoreUnchanged() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let monitor = root.appendingPathComponent("monitor", isDirectory: true)
        let store = monitor.appendingPathComponent("subagents", isDirectory: true)
        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)

        // A live entry, plus decoys a path built from an unchecked id would reach.
        let start = try H.objects("start.jsonl")[0]
        let stop = try H.objects("stop.jsonl")[0]
        let end = try H.objects("end.jsonl")[0]
        #expect(H.kind(HookHandler.handle(stdin: try H.payload(start), store: store, now: H.t0)) == "created")
        for decoy in [
            monitor.appendingPathComponent("escape/keep"),
            store.appendingPathComponent("x/y/keep"),
            store.appendingPathComponent("a..b/keep"),
            store.appendingPathComponent("escape"),
            sessionDir.appendingPathComponent("x/y"),
            sessionDir.appendingPathComponent("a..b"),
        ] {
            try fm.createDirectory(at: decoy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("decoy\n".utf8).write(to: decoy)
        }

        var cases = try H.ignoredKinds()
        cases.append(("Stop with no entry in a session with no directory",
                      try H.payload(stop, ["session_id": H.otherSession])))
        cases.append(("Start with empty agent_type in a session with no directory",
                      try H.payload(start, ["session_id": H.otherSession, "agent_type": ""])))
        cases.append(("malformed JSON: not JSON", Data("not json".utf8)))
        cases.append(("malformed JSON: empty stdin", Data()))
        cases.append(("unknown event in a session with no directory",
                      try H.payload(start, ["session_id": H.otherSession, "hook_event_name": "Notification"])))
        let bad: [(String, Any)] = [
            ("missing", NSNull()), ("empty", ""), ("containing /", "x/y"),
            ("containing ..", ".."), ("containing .. inside", "a..b"), ("escaping", "../escape"),
        ]
        for (name, value) in bad {
            cases.append(("Start with session_id \(name)", try H.payload(start, ["session_id": value])))
            cases.append(("Stop with session_id \(name)", try H.payload(stop, ["session_id": value])))
            cases.append(("SessionEnd with session_id \(name)", try H.payload(end, ["session_id": value])))
            cases.append(("Start with agent_id \(name)", try H.payload(start, ["agent_id": value])))
            cases.append(("Stop with agent_id \(name)", try H.payload(stop, ["agent_id": value])))
        }

        for (label, data) in cases {
            let before = H.snapshot(root)
            let outcome = HookHandler.handle(stdin: data, store: store, now: H.t0.addingTimeInterval(30))
            #expect(H.isIgnored(outcome), "\(label): \(outcome)")
            #expect(H.snapshot(root) == before, "\(label) changed the store")
        }
        // Floor: the live entry is still there.
        #expect(H.names(sessionDir)?.contains(H.agent1) == true)
        #expect(H.tempFiles(root).isEmpty)
    }

    @Test("A Stop with no entry returns ignored(no entry)")
    func stopWithNoEntryReason() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let stop = try H.lines("stop.jsonl")[0]
        // Stop before any Start, into a store root that does not exist.
        #expect(H.isNoEntry(HookHandler.handle(stdin: stop, store: store, now: H.t0)))
        #expect(H.snapshot(root).isEmpty)
    }

    @Test("A SessionEnd with an empty session_id does not remove <store> (control)")
    func sessionEndWithEmptySessionIdKeepsStore() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        for line in try H.lines("start.jsonl") {
            _ = HookHandler.handle(stdin: line, store: store, now: H.t0)
        }
        let before = H.snapshot(store)
        #expect(!before.isEmpty)

        let end = try H.payload(H.objects("end.jsonl")[0], ["session_id": ""])
        #expect(H.isIgnored(HookHandler.handle(stdin: end, store: store, now: H.t0)))
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: store.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(H.snapshot(store) == before)
        #expect(H.names(store.appendingPathComponent(H.fixtureSession)) == [H.agent1, H.agent2])
    }

    // MARK: Criterion 7

    @Test("A Start into a store root that does not exist creates <store>/<session_id>/")
    func startCreatesMissingStoreRoot() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent(".claude/monitor/subagents", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".claude").path))

        let outcome = HookHandler.handle(stdin: try H.lines("start.jsonl")[0], store: store, now: H.t0)
        #expect(H.kind(outcome) == "created")
        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)
        #expect(H.names(sessionDir) == [H.agent1])
        let expected = try H.expectedTranscriptPath(H.objects("start.jsonl")[0])
        #expect(H.content(sessionDir.appendingPathComponent(H.agent1)) == expected)
        #expect(H.tempFiles(root).isEmpty)
    }

    @Test("SessionEnd removes <store>/<session_id> and leaves other sessions' directories")
    func sessionEndRemovesOnlyItsSession() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let starts = try H.objects("start.jsonl")
        for start in starts {
            _ = HookHandler.handle(stdin: try H.payload(start), store: store, now: H.t0)
        }
        _ = HookHandler.handle(
            stdin: try H.payload(starts[0], ["session_id": H.otherSession]), store: store, now: H.t0)
        #expect(H.names(store) == [H.fixtureSession, H.otherSession])
        let otherBefore = H.snapshot(store.appendingPathComponent(H.otherSession))

        let outcome = HookHandler.handle(stdin: try H.lines("end.jsonl")[0], store: store, now: H.t0)
        #expect(H.kind(outcome) == "removedSession")
        #expect(!FileManager.default.fileExists(atPath: store.appendingPathComponent(H.fixtureSession).path))
        #expect(H.names(store) == [H.otherSession])
        #expect(H.snapshot(store.appendingPathComponent(H.otherSession)) == otherBefore)
        #expect(H.names(store.appendingPathComponent(H.otherSession)) == [H.agent1])
    }

    @Test("A Start after SessionEnd recreates the session directory with one entry")
    func startAfterSessionEnd() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)
        let sessionDir = store.appendingPathComponent(H.fixtureSession, isDirectory: true)
        let starts = try H.lines("start.jsonl")
        for start in starts {
            _ = HookHandler.handle(stdin: start, store: store, now: H.t0)
        }
        #expect(H.kind(HookHandler.handle(stdin: try H.lines("end.jsonl")[0], store: store, now: H.t0)) == "removedSession")
        #expect(!FileManager.default.fileExists(atPath: sessionDir.path))

        let outcome = HookHandler.handle(stdin: starts[1], store: store, now: H.t0.addingTimeInterval(1))
        #expect(H.kind(outcome) == "created")
        #expect(H.names(sessionDir) == [H.agent2])
        #expect(H.tempFiles(root).isEmpty)
    }

    // MARK: Criterion 8

    @Test("Over the fixtures plus one payload of each ignored kind, outcomes tally to the payloads replayed, each counted once")
    func outcomesTallyToPayloads() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("subagents", isDirectory: true)

        let ignored = try H.ignoredKinds()
        let payloads = try H.lines("start.jsonl") + H.lines("stop.jsonl") + ignored.map { $0.data }
            + H.lines("end.jsonl")

        var tally: [String: Int] = [:]
        for payload in payloads {
            tally[H.kind(HookHandler.handle(stdin: payload, store: store, now: H.t0)), default: 0] += 1
        }

        #expect(tally.values.reduce(0, +) == payloads.count)
        #expect(tally["unknown"] == nil)
        #expect(tally["created"] == 2)
        #expect(tally["replaced"] == nil)
        #expect(tally["stopped"] == 2)
        #expect(tally["removedSession"] == 1)
        #expect(tally["ignored"] == 2 + ignored.count)
        #expect(H.tempFiles(root).isEmpty)
    }
}
