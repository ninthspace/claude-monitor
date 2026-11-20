// Independent tests: 01-01-epic-session-discovery Story 1
// "Package skeleton and tolerant session decoding"
// Boundary: SessionDecoder.decode(directory: URL) -> DecodeResult
//   (DecodeResult.sessions: [Session], DecodeResult.failures: [Int32: String])
// Malformed and variant files are written to a fresh temporary directory per test;
// Fixtures/sessions/ is read but never changed.

import Foundation
import Testing

@testable import MonitorCore

/// Helpers for the 01-01 Story 1 tests. Namespaced so they cannot collide with other files.
private enum S0101Story1 {
    static var fixturesSessions: URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
            .appendingPathComponent("sessions", isDirectory: true)
    }

    static let samplePids: [Int32] = [1001, 1002, 1003, 1004, 1005, 1006, 1007]

    /// A fresh, empty temporary directory.
    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-01-01-1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A temporary directory holding a copy of the seven sample session files.
    static func makeTempDirWithSample() throws -> URL {
        let dir = try makeTempDir()
        for pid in samplePids {
            try FileManager.default.copyItem(
                at: fixturesSessions.appendingPathComponent("\(pid).json"),
                to: dir.appendingPathComponent("\(pid).json"))
        }
        return dir
    }

    /// The sample file for `pid` as a JSON object.
    static func sampleObject(_ pid: Int32) throws -> [String: Any] {
        let data = try Data(contentsOf: fixturesSessions.appendingPathComponent("\(pid).json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A variant of sample 1001 re-identified as `pid` (the `pid` field set to `pid`),
    /// with `changes` applied: a value of NSNull() removes the key.
    static func variant(pid: Int32, _ changes: [String: Any] = [:]) throws -> [String: Any] {
        var object = try sampleObject(1001)
        object["pid"] = Int(pid)
        for (key, value) in changes {
            if value is NSNull {
                object.removeValue(forKey: key)
            } else {
                object[key] = value
            }
        }
        return object
    }

    static func write(_ object: [String: Any], named name: String, in dir: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try data.write(to: dir.appendingPathComponent(name))
    }

    static func writeRaw(_ text: String, named name: String, in dir: URL) throws {
        try Data(text.utf8).write(to: dir.appendingPathComponent(name))
    }

    static func session(_ pid: Int32, in result: DecodeResult) -> Session? {
        result.sessions.first { $0.pid == pid }
    }

    static func millisToDate(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber else { return nil }
        return Date(timeIntervalSince1970: Double(number.int64Value) / 1000)
    }

    static func sameInstant(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a.timeIntervalSince1970 - b.timeIntervalSince1970) < 0.0005
    }

    static func jsonFileCount(in dir: URL) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".json") }
            .count
    }
}

@Suite("01-01 Story 1: tolerant session decoding")
struct SessionDecoderStory1Tests {
    fileprivate typealias H = S0101Story1

    // MARK: Sample integrity

    @Test("Sample: identity pid + procStart is unique, and each file name's pid matches its pid field")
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

    // MARK: Criterion 2

    @Test("Decoding Fixtures/sessions/ returns all seven sessions with every field read from the file")
    func decodesEverySampleFieldFromFile() throws {
        let result = SessionDecoder.decode(directory: H.fixturesSessions)

        #expect(result.sessions.count == 7)
        #expect(result.failures.isEmpty)
        #expect(Set(result.sessions.map(\.pid)) == Set(H.samplePids))

        for pid in H.samplePids {
            let file = try H.sampleObject(pid)
            let session = try #require(H.session(pid, in: result), "session \(pid) missing")
            #expect(session.pid == pid)
            #expect(session.sessionId == file["sessionId"] as? String)
            #expect(session.cwd == file["cwd"] as? String)
            #expect(session.status == file["status"] as? String)
            #expect(session.name == file["name"] as? String)
            #expect(session.kind == file["kind"] as? String)
            #expect(session.waitingFor == file["waitingFor"] as? String)
            #expect(session.procStart == file["procStart"] as? String)
            #expect(H.sameInstant(session.startedAt, H.millisToDate(file["startedAt"])))
            #expect(H.sameInstant(session.statusUpdatedAt, H.millisToDate(file["statusUpdatedAt"])))
            #expect(session.startedAt != nil)
            #expect(session.statusUpdatedAt != nil)
        }

        // Floor: the one waiting session carries its waitingFor; the others have none.
        #expect(H.session(1005, in: result)?.waitingFor == "input needed")
        #expect(H.session(1005, in: result)?.status == "waiting")
        #expect(H.session(1001, in: result)?.waitingFor == nil)
    }

    @Test("startedAt is converted from epoch milliseconds: 1795079631574 is 2026-11-19 09:13:51.574 UTC")
    func convertsEpochMilliseconds() throws {
        let result = SessionDecoder.decode(directory: H.fixturesSessions)
        let session = try #require(H.session(1001, in: result))
        let startedAt = try #require(session.startedAt)

        #expect(abs(startedAt.timeIntervalSince1970 - 1_795_079_631.574) < 0.0005)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .nanosecond], from: startedAt)
        #expect(c.year == 2026)
        #expect(c.month == 11)
        #expect(c.day == 19)
        #expect(c.hour == 9)
        #expect(c.minute == 13)
        #expect(c.second == 51)
        let millis = Int((Double(c.nanosecond ?? 0) / 1_000_000).rounded())
        #expect(millis == 574)

        // statusUpdatedAt uses the same conversion (1795087809728 ms).
        let updated = try #require(session.statusUpdatedAt)
        #expect(abs(updated.timeIntervalSince1970 - 1_795_087_809.728) < 0.0005)
    }

    @Test("A <pid>.<hash>.key file beside the session files is ignored")
    func ignoresKeyFile() throws {
        let dir = try H.makeTempDirWithSample()
        defer { try? FileManager.default.removeItem(at: dir) }
        try H.writeRaw("not json at all \u{0}\u{1}", named: "1001.3f9a2c7b.key", in: dir)
        try H.writeRaw("{\"pid\": 1008}", named: "1008.abcdef01.key", in: dir)

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.sessions.count == 7)
        #expect(Set(result.sessions.map(\.pid)) == Set(H.samplePids))
        #expect(result.failures.isEmpty)
    }

    // MARK: Criterion 3

    @Test("One file per optional key missing that key decodes with that field nil")
    func missingOptionalKeysDecodeAsNil() throws {
        let dir = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cases: [(pid: Int32, key: String)] = [
            (2101, "name"), (2102, "kind"), (2103, "waitingFor"),
            (2104, "procStart"), (2105, "startedAt"), (2106, "statusUpdatedAt"),
        ]
        for c in cases {
            // waitingFor is absent from 1001; give every file a waitingFor first so its removal is real.
            var changes: [String: Any] = ["waitingFor": "input needed"]
            changes[c.key] = NSNull()
            try H.write(try H.variant(pid: c.pid, changes), named: "\(c.pid).json", in: dir)
        }

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.failures.isEmpty)
        #expect(result.sessions.count == cases.count)
        for c in cases {
            let s = try #require(H.session(c.pid, in: result), "file missing \(c.key) did not decode")
            #expect(s.sessionId == "00000000-0000-4000-8000-000000000001")
            #expect(s.cwd == "/Users/user/Work/git/project-a")
            #expect(s.status == "idle")
            #expect((s.name == nil) == (c.key == "name"))
            #expect((s.kind == nil) == (c.key == "kind"))
            #expect((s.waitingFor == nil) == (c.key == "waitingFor"))
            #expect((s.procStart == nil) == (c.key == "procStart"))
            #expect((s.startedAt == nil) == (c.key == "startedAt"))
            #expect((s.statusUpdatedAt == nil) == (c.key == "statusUpdatedAt"))
        }
    }

    @Test("One file per optional key with the wrong JSON type decodes with that field nil")
    func wrongTypedOptionalKeysDecodeAsNil() throws {
        let dir = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cases: [(pid: Int32, key: String, value: Any)] = [
            (2201, "name", 3),
            (2202, "kind", 3),
            (2203, "waitingFor", 3),
            (2204, "procStart", 3),
            (2205, "startedAt", "x"),
            (2206, "statusUpdatedAt", "x"),
        ]
        for c in cases {
            var changes: [String: Any] = ["waitingFor": "input needed"]
            changes[c.key] = c.value
            try H.write(try H.variant(pid: c.pid, changes), named: "\(c.pid).json", in: dir)
        }

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.failures.isEmpty)
        #expect(result.sessions.count == cases.count)
        for c in cases {
            let s = try #require(H.session(c.pid, in: result), "file with wrong-typed \(c.key) did not decode")
            #expect(s.sessionId == "00000000-0000-4000-8000-000000000001")
            #expect(s.cwd == "/Users/user/Work/git/project-a")
            #expect(s.status == "idle")
            #expect((s.name == nil) == (c.key == "name"))
            #expect((s.kind == nil) == (c.key == "kind"))
            #expect((s.waitingFor == nil) == (c.key == "waitingFor"))
            #expect((s.procStart == nil) == (c.key == "procStart"))
            #expect((s.startedAt == nil) == (c.key == "startedAt"))
            #expect((s.statusUpdatedAt == nil) == (c.key == "statusUpdatedAt"))
        }
    }

    @Test("A file with an extra unknown key decodes")
    func unknownKeyDecodes() throws {
        let dir = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try H.write(
            try H.variant(pid: 2301, [
                "futureField": ["nested": [1, 2, 3], "flag": true],
                "anotherNewKey": "value",
            ]),
            named: "2301.json", in: dir)

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.failures.isEmpty)
        let s = try #require(H.session(2301, in: result))
        #expect(s.sessionId == "00000000-0000-4000-8000-000000000001")
        #expect(s.cwd == "/Users/user/Work/git/project-a")
        #expect(s.status == "idle")
        #expect(s.name == "session-1")
        #expect(s.procStart == "Thu Nov 19 09:13:46 2026")
    }

    @Test("A file with status \"compacting\" decodes with that status")
    func compactingStatusDecodes() throws {
        let dir = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try H.write(try H.variant(pid: 2401, ["status": "compacting"]), named: "2401.json", in: dir)

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.failures.isEmpty)
        let s = try #require(H.session(2401, in: result))
        #expect(s.status == "compacting")
    }

    // MARK: Criterion 4

    @Test("Invalid JSON and each missing required key are failures keyed by the file name's pid; every other file still decodes")
    func badFilesAreFailuresAndOthersDecode() throws {
        let dir = try H.makeTempDirWithSample()
        defer { try? FileManager.default.removeItem(at: dir) }

        try H.writeRaw("{\"pid\": 2501, \"sessionId\": ", named: "2501.json", in: dir)  // truncated, not valid JSON
        try H.write(try H.variant(pid: 2502, ["pid": NSNull()]), named: "2502.json", in: dir)
        try H.write(try H.variant(pid: 2503, ["cwd": NSNull()]), named: "2503.json", in: dir)
        try H.write(try H.variant(pid: 2504, ["sessionId": NSNull()]), named: "2504.json", in: dir)
        try H.write(try H.variant(pid: 2505, ["status": NSNull()]), named: "2505.json", in: dir)
        let badPids: [Int32] = [2501, 2502, 2503, 2504, 2505]

        let result = SessionDecoder.decode(directory: dir)

        // Floor: each bad file is a failure under its file name's pid, with a reason.
        for pid in badPids {
            let reason = try #require(result.failures[pid], "no failure recorded for \(pid).json")
            #expect(!reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(H.session(pid, in: result) == nil)
        }
        #expect(result.failures.count == badPids.count)

        // Control: a decoder that stops at the first bad file misses some of these.
        #expect(result.sessions.count == 7)
        #expect(Set(result.sessions.map(\.pid)) == Set(H.samplePids))
    }

    @Test("A directory with only bad files reports every one of them")
    func onlyBadFilesAllReported() throws {
        let dir = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try H.writeRaw("not json", named: "2601.json", in: dir)
        try H.writeRaw("[1, 2", named: "2602.json", in: dir)
        try H.write(try H.variant(pid: 2603, ["status": NSNull()]), named: "2603.json", in: dir)

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.sessions.isEmpty)
        #expect(Set(result.failures.keys) == [2601, 2602, 2603])
    }

    // MARK: Criterion 5

    @Test("Every *.json file is in sessions or failures, and the counts sum to the number of *.json files")
    func conservationOfFiles() throws {
        let dir = try H.makeTempDirWithSample()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Good variants.
        try H.write(try H.variant(pid: 2701, ["status": "compacting"]), named: "2701.json", in: dir)
        try H.write(try H.variant(pid: 2702, ["name": NSNull(), "kind": 7]), named: "2702.json", in: dir)
        // Bad variants.
        try H.writeRaw("", named: "2703.json", in: dir)
        try H.write(try H.variant(pid: 2704, ["cwd": NSNull()]), named: "2704.json", in: dir)
        try H.write(try H.variant(pid: 2705, ["pid": 2799]), named: "2705.json", in: dir)
        // Not *.json: ignored.
        try H.writeRaw("x", named: "1001.deadbeef.key", in: dir)
        try H.writeRaw("{}", named: "notes.txt", in: dir)

        let result = SessionDecoder.decode(directory: dir)
        let jsonCount = try H.jsonFileCount(in: dir)

        #expect(jsonCount == 12)
        #expect(result.sessions.count + result.failures.count == jsonCount)

        let sessionPids = Set(result.sessions.map(\.pid))
        let failurePids = Set(result.failures.keys)
        #expect(sessionPids.isDisjoint(with: failurePids))
        #expect(result.sessions.count == sessionPids.count)
        #expect(sessionPids == Set(H.samplePids + [2701, 2702]))
        #expect(failurePids == [2703, 2704, 2705])
    }

    @Test("When the file name's pid and the pid field differ, the file name wins and the file fails with reason \"pid mismatch\"")
    func pidMismatchIsFailure() throws {
        let dir = try H.makeTempDirWithSample()
        defer { try? FileManager.default.removeItem(at: dir) }
        try H.write(try H.variant(pid: 2802), named: "2801.json", in: dir)

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.failures[2801] == "pid mismatch")
        #expect(result.failures[2802] == nil)
        #expect(H.session(2801, in: result) == nil)
        #expect(H.session(2802, in: result) == nil)
        let jsonCount = try H.jsonFileCount(in: dir)
        #expect(result.sessions.count == 7)
        #expect(result.sessions.count + result.failures.count == jsonCount)
    }

    @Test("Sessions distinct by pid that share sessionId, cwd, name, kind, status and timestamps are all kept")
    func distinctPidsSharingAttributesAreAllKept() throws {
        let dir = try H.makeTempDirWithSample()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Copies of 1001 differing only in pid (and procStart, the other half of the identity).
        try H.write(try H.variant(pid: 2901), named: "2901.json", in: dir)
        try H.write(
            try H.variant(pid: 2902, ["procStart": "Thu Nov  5 09:00:00 2026"]),
            named: "2902.json", in: dir)

        let result = SessionDecoder.decode(directory: dir)

        // Control: a decoder keyed on sessionId, cwd or name returns only one of 1001, 2901, 2902.
        #expect(result.failures.isEmpty)
        #expect(result.sessions.count == 9)
        for pid: Int32 in [1001, 2901, 2902] {
            let s = try #require(H.session(pid, in: result), "session \(pid) dropped")
            #expect(s.sessionId == "00000000-0000-4000-8000-000000000001")
            #expect(s.cwd == "/Users/user/Work/git/project-a")
        }
        #expect(H.session(2902, in: result)?.procStart == "Thu Nov  5 09:00:00 2026")
    }

    // MARK: Criterion 6

    @Test("A missing directory returns no sessions and no failures without throwing")
    func missingDirectory() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-01-01-1-absent-\(UUID().uuidString)", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: dir.path))

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.sessions.isEmpty)
        #expect(result.failures.isEmpty)
    }

    @Test("An empty directory returns no sessions and no failures without throwing")
    func emptyDirectory() throws {
        let dir = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = SessionDecoder.decode(directory: dir)

        #expect(result.sessions.isEmpty)
        #expect(result.failures.isEmpty)
    }
}
