// Independent tests: 01-02-epic-subagent-hooks Story 1
// "Hook subcommand writes the subagent store" — integration criteria (the built binary).
// Boundary: the debug `claude-monitor` built beside the test bundle, run as
//   `claude-monitor hook` with HOME set to a temporary directory and one payload on stdin.
//   It resolves the store as $HOME/.claude/monitor/subagents, prints nothing and exits 0.
// Stored state read: files under $HOME/.claude/monitor/subagents/<session_id>/.
// Each payload is written to a file outside HOME and given to the child as stdin.
// The tests fail, not skip, when the binary is missing.

import Foundation
import Testing

@testable import MonitorCore

private enum S0102Story1Integration {
    typealias H = S0102Story1

    /// The executable built beside the test bundle.
    static var executable: URL {
        Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent("claude-monitor")
    }

    static func requireExecutable() throws {
        try #require(
            FileManager.default.isExecutableFile(atPath: executable.path),
            "claude-monitor is not built at \(executable.path)")
    }

    static func store(home: URL) -> URL {
        home.appendingPathComponent(".claude/monitor/subagents", isDirectory: true)
    }

    static func environment(home: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        return environment
    }

    /// Writes `payload` to a new file in `scratch` and returns its URL.
    static func payloadFile(_ payload: Data, in scratch: URL) throws -> URL {
        let file = scratch.appendingPathComponent("payload-\(UUID().uuidString).json")
        try payload.write(to: file)
        return file
    }

    /// A configured, not yet started `claude-monitor hook` reading `input`, with stdout to `out`.
    static func hookProcess(home: URL, input: FileHandle, out: Any) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["hook"]
        process.environment = environment(home: home)
        process.standardInput = input
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        return process
    }

    /// Waits for `process` for up to 20 s, then kills it.
    static func wait(_ process: Process) {
        let deadline = Date().addingTimeInterval(20)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.002)
        }
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()
    }

    /// Runs `claude-monitor hook` once with `payload` on stdin, returning stdout, exit status
    /// and wall time from launch to exit.
    static func runHook(_ payload: Data, home: URL, scratch: URL) throws -> (
        stdout: Data, status: Int32, seconds: Double
    ) {
        let file = try payloadFile(payload, in: scratch)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let out = Pipe()
        let process = hookProcess(home: home, input: input, out: out)
        let clock = ContinuousClock()
        let began = clock.now
        try process.run()
        process.waitUntilExit()
        let elapsed = clock.now - began
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let seconds = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1e18
        return (stdout, process.terminationStatus, seconds)
    }
}

@Suite("01-02 Story 1: claude-monitor hook binary", .serialized)
struct HookBinaryStory1IntegrationTests {
    fileprivate typealias I = S0102Story1Integration
    typealias H = S0102Story1

    // MARK: Criterion 10

    @Test("50 hook processes started concurrently with distinct agent_ids in one session leave 50 entries and no temp files")
    func fiftyConcurrentStarts() throws {
        try I.requireExecutable()
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let start = try H.objects("start.jsonl")[0]
        let agents = (0..<50).map { String(format: "a1%015d", $0) }
        var processes: [Process] = []
        for agent in agents {
            let file = try I.payloadFile(try H.payload(start, ["agent_id": agent]), in: scratch)
            let input = try FileHandle(forReadingFrom: file)
            let process = I.hookProcess(home: home, input: input, out: FileHandle.nullDevice)
            try process.run()
            try input.close()
            processes.append(process)
        }
        for process in processes {
            I.wait(process)
        }

        #expect(processes.allSatisfy { $0.terminationStatus == 0 })
        let sessionDir = I.store(home: home).appendingPathComponent(H.fixtureSession, isDirectory: true)
        #expect(H.names(sessionDir) == Set(agents))
        for agent in agents {
            let expected = try H.expectedTranscriptPath(
                start.merging(["agent_id": agent as Any]) { _, new in new })
            #expect(H.content(sessionDir.appendingPathComponent(agent)) == expected)
        }
        #expect(H.tempFiles(home).isEmpty)
    }

    // MARK: Criterion 11

    @Test("Given malformed JSON, the binary exits 0 with empty stdout and leaves the store unchanged")
    func malformedJsonExitsZero() throws {
        try I.requireExecutable()
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        // A store holding one entry, written directly.
        let sessionDir = I.store(home: home).appendingPathComponent(H.fixtureSession, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let expected = try H.expectedTranscriptPath(H.objects("start.jsonl")[0])
        try Data(expected.utf8).write(to: sessionDir.appendingPathComponent(H.agent1))
        let before = H.snapshot(home)

        for payload in [Data("{\"session_id\": \"00000000-0000-4000-8000-0000".utf8), Data("not json".utf8)] {
            let result = try I.runHook(payload, home: home, scratch: scratch)
            #expect(result.status == 0)
            #expect(result.stdout.isEmpty)
            #expect(H.snapshot(home) == before)
        }
        #expect(H.tempFiles(home).isEmpty)
    }

    @Test("Given a valid Start with a read-only store root and no session directory, the binary exits 0 with empty stdout and leaves the store unchanged")
    func readOnlyStoreRootExitsZero() throws {
        try I.requireExecutable()
        let root = try H.makeTempDir()
        let home = root.appendingPathComponent("home", isDirectory: true)
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        let store = I.store(home: home)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.path)
            try? FileManager.default.removeItem(at: root)
        }
        let before = H.snapshot(home)

        let result = try I.runHook(try H.lines("start.jsonl")[0], home: home, scratch: scratch)
        #expect(result.status == 0)
        #expect(result.stdout.isEmpty)
        #expect(H.names(store) == [])
        #expect(H.snapshot(home) == before)
    }

    // MARK: Criterion 12

    @Test("After one warm-up run, 100 hook invocations over the fixture payloads have p95 wall time under 100 ms, all exit 0, all print nothing")
    func p95UnderOneHundredMilliseconds() throws {
        try I.requireExecutable()
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let payloads = try H.lines("start.jsonl") + H.lines("stop.jsonl") + H.lines("end.jsonl")
        #expect(payloads.count == 7)

        _ = try I.runHook(payloads[0], home: home, scratch: scratch)

        var times: [Double] = []
        var statuses: [Int32] = []
        var outputs = 0
        for index in 0..<100 {
            let result = try I.runHook(payloads[index % payloads.count], home: home, scratch: scratch)
            times.append(result.seconds)
            statuses.append(result.status)
            outputs += result.stdout.count
        }

        #expect(times.count == 100)
        let p95 = times.sorted()[94]
        #expect(p95 < 0.100, "p95 \(Int(p95 * 1000)) ms")
        #expect(statuses.allSatisfy { $0 == 0 }, "statuses \(Set(statuses))")
        #expect(outputs == 0)
        #expect(H.tempFiles(home).isEmpty)
    }
}
