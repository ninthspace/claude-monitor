// Independent tests: 01-02-epic-subagent-hooks Story 2
// "Subagent count per session" — integration criterion (NFR2, the built binary).
// Boundary: the debug `claude-monitor` built beside the test bundle, run as
//   `claude-monitor debug-sweep <store>`, which runs SubagentCounter.counts over every session
//   directory in <store> (each directory name a live session, installed true, no installedAt)
//   with the real filesystem stat, and prints the counts.
// Measured: the child's maximum resident set from `wait4` rusage (`ru_maxrss`, bytes on macOS).
// Readings: the printed format is open; the tests read only that the output holds the
//   session's count, 20, as a token of its own, so a sweep that counts nothing cannot pass. The child's exit status 0 is
//   asserted. The tests fail, not skip, when the binary is missing.
// Store layout and transcript-path layout follow Fixtures/hooks/ (the sample's session id and
// agent id form); the transcripts are files in a temporary directory.

import Foundation
import Testing

@testable import MonitorCore

private enum S0102Story2Sweep {
    static let transcriptSize: UInt64 = 100 * 1024 * 1024
    static let entryCount = 20

    static var executable: URL {
        Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent("claude-monitor")
    }

    static func requireExecutable() throws {
        try #require(
            FileManager.default.isExecutableFile(atPath: executable.path),
            "claude-monitor is not built at \(executable.path)")
    }

    /// A store at `root/<label>/subagents` with one session directory (the sample's session id)
    /// holding 20 un-stopped entries, each pointing at its own transcript file of `size` bytes
    /// (sparse when non-zero).
    static func makeStore(root: URL, label: String, size: UInt64) throws -> URL {
        let fm = FileManager.default
        let start = try #require(try S0102Story2.hookObjects("start.jsonl").first)
        let session = try #require(start["session_id"] as? String)
        let base = root.appendingPathComponent(label, isDirectory: true)
        let store = base.appendingPathComponent("subagents", isDirectory: true)
        let sessionDir = store.appendingPathComponent(session, isDirectory: true)
        let transcripts = base.appendingPathComponent("projects/\(session)/subagents", isDirectory: true)
        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: transcripts, withIntermediateDirectories: true)
        for n in 0..<entryCount {
            let agent = S0102Story2.agentID(100 + n)
            let transcript = transcripts.appendingPathComponent("agent-\(agent).jsonl")
            #expect(fm.createFile(atPath: transcript.path, contents: nil))
            if size > 0 {
                let handle = try FileHandle(forWritingTo: transcript)
                try handle.truncate(atOffset: size)
                try handle.close()
            }
            let attributes = try fm.attributesOfItem(atPath: transcript.path)
            #expect((attributes[.size] as? NSNumber)?.uint64Value == size)
            try Data(transcript.path.utf8).write(to: sessionDir.appendingPathComponent(agent))
        }
        return store
    }

    /// The output split on every character that is not a letter or digit.
    static func tokens(_ output: String) -> Set<String> {
        Set(output.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }

    /// Runs `claude-monitor debug-sweep <store>` and returns its exit status, stdout and
    /// maximum resident set in bytes.
    static func sweep(store: URL, scratch: URL) throws -> (status: Int32, stdout: String, maxRSS: Int) {
        let outPath = scratch.appendingPathComponent("out-\(UUID().uuidString).txt").path
        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, outPath, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

        let args = [executable.path, "debug-sweep", store.path]
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { for arg in argv { free(arg) } }

        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, executable.path, &actions, nil, &argv, environ)
        try #require(spawned == 0, "posix_spawn failed: \(spawned)")

        var status: Int32 = 0
        var usage = rusage()
        var waited: pid_t
        repeat {
            waited = wait4(pid, &status, 0, &usage)
        } while waited == -1 && errno == EINTR
        try #require(waited == pid, "wait4 failed: \(errno)")

        let exited = (status & 0x7f) == 0
        let code: Int32 = exited ? (status >> 8) & 0xff : -1
        let stdout = (try? String(contentsOfFile: outPath, encoding: .utf8)) ?? ""
        return (code, stdout, Int(usage.ru_maxrss))
    }
}

@Suite("01-02 Story 2: debug-sweep memory", .serialized)
struct SubagentSweepMemoryStory2Tests {
    fileprivate typealias I = S0102Story2Sweep

    // MARK: Criterion 6

    @Test("debug-sweep over 20 entries pointing at sparse 100 MB transcripts peaks under 20 MB above the same sweep over 20 empty transcripts")
    func sweepMemoryDoesNotGrowWithTranscriptSize() throws {
        try I.requireExecutable()
        let root = try S0102Story2.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let emptyStore = try I.makeStore(root: root, label: "empty", size: 0)
        let largeStore = try I.makeStore(root: root, label: "large", size: I.transcriptSize)

        let baseline = try I.sweep(store: emptyStore, scratch: scratch)
        let large = try I.sweep(store: largeStore, scratch: scratch)

        #expect(baseline.status == 0)
        #expect(large.status == 0)
        #expect(I.tokens(baseline.stdout).contains("\(I.entryCount)"), "baseline output: \(baseline.stdout)")
        #expect(I.tokens(large.stdout).contains("\(I.entryCount)"), "large output: \(large.stdout)")
        #expect(baseline.maxRSS > 0)
        let difference = large.maxRSS - baseline.maxRSS
        #expect(
            difference < 20 * 1024 * 1024,
            "peak RSS \(large.maxRSS) bytes vs baseline \(baseline.maxRSS) bytes")
    }
}
