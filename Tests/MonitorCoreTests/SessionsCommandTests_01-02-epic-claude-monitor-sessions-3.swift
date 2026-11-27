// Independent tests: 01-02-epic-claude-monitor-sessions Story 3 "claude-monitor sessions --json".
//
// Boundary (MonitorCore):
//   SessionsCommand.render(stateFile: URL, isApp: (Int32) -> Bool) -> (output: String, status: Int32)
//     reads `sessions.json` at `stateFile`; `isApp` is the outbound seam and is faked here.
//   AppCheck.isApp(pid: Int32, ownPid: Int32) -> Bool, the real check.
//
// Seam chosen for AppCheck: these tests call
//   AppCheck.isApp(pid: Int32, ownPid: Int32, executable: String) -> Bool
// where `executable` is the path of the Claude Monitor app's executable. `isApp(pid:ownPid:)` is the
// same check with `executable` defaulting to the installed app's executable
// (`$HOME/Applications/ClaudeMonitor.app/Contents/MacOS/claude-monitor`, per scripts/install.sh).
// Tests cannot rely on the installed app, so "the Claude Monitor app's executable" here is the
// `claude-monitor` executable built beside the test bundle, kept alive as `claude-monitor hook`
// waiting on an open stdin pipe, with HOME pointed at a temporary directory. "Another executable"
// is /bin/sleep.

import Foundation
import Testing

@testable import MonitorCore

@Suite("claude-monitor sessions --json (01-02-epic-claude-monitor-sessions-3)")
struct SessionsCommandTests_01_02_epic_claude_monitor_sessions_3 {
    // MARK: - Fixtures

    static let appPid: Int32 = 40841

    /// A `sessions.json` as Story 1's `SessionsFile.write` produces it: pretty-printed, sorted keys,
    /// optional fields written as null.
    static let sessionsJSON = """
        {
          "appPid" : 40841,
          "sessions" : [
            {
              "cwd" : "/Users/someone/Work/git/project-b",
              "displayName" : "project-b",
              "folder" : "project-b",
              "pid" : 2410,
              "sessionId" : "00000000-0000-4000-8000-000000002410",
              "state" : "waiting",
              "terminal" : "Ghostty",
              "title" : null,
              "waitingFor" : "permission"
            },
            {
              "cwd" : "/Users/someone/Work/git",
              "displayName" : "Stream Deck setup",
              "folder" : "git",
              "pid" : 2408,
              "sessionId" : "00000000-0000-4000-8000-000000002408",
              "state" : "busy",
              "terminal" : "Ghostty",
              "title" : "Stream Deck setup",
              "waitingFor" : null
            },
            {
              "cwd" : "/Users/someone/Work/git/project-a",
              "displayName" : "project-a",
              "folder" : "project-a",
              "pid" : 2420,
              "sessionId" : "00000000-0000-4000-8000-000000002420",
              "state" : "compacting",
              "terminal" : null,
              "title" : null,
              "waitingFor" : null
            }
          ],
          "updatedAt" : "2026-11-26T10:15:00Z",
          "version" : 1
        }
        """

    static let noFileOutput: [String: Any] = ["version": 1, "sessions": [Any](), "appRunning": false]

    static func tempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sessions-command-01-02-3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func writeStateFile(_ text: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("sessions.json")
        try Data(text.utf8).write(to: url)
        return url
    }

    static func parse(_ output: String) throws -> [String: Any] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let object = try JSONSerialization.jsonObject(with: Data(trimmed.utf8))
        return try #require(object as? [String: Any], "output is not a JSON object: \(output)")
    }

    static func same(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        NSDictionary(dictionary: a).isEqual(to: b)
    }

    // MARK: - A file with sessions

    @Test("a file with sessions prints its content plus appRunning, and exits 0")
    func fileWithSessions() throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateFile = try Self.writeStateFile(Self.sessionsJSON, in: dir)
        let content = try #require(
            try JSONSerialization.jsonObject(with: Data(Self.sessionsJSON.utf8)) as? [String: Any])

        var asked: [Int32] = []
        let result = SessionsCommand.render(stateFile: stateFile, isApp: { pid in
            asked.append(pid)
            return pid == Self.appPid
        })

        #expect(result.status == 0)
        var output = try Self.parse(result.output)
        #expect(output["appRunning"] as? Bool == true)
        #expect(asked.contains(Self.appPid))
        output.removeValue(forKey: "appRunning")
        #expect(Self.same(output, content), "output apart from appRunning: \(output)")
        // Floor: every session in the file is in the output.
        let pids = (output["sessions"] as? [[String: Any]] ?? []).compactMap { ($0["pid"] as? NSNumber)?.int32Value }
        #expect(pids == [2410, 2408, 2420])
    }

    @Test("appRunning is false when the check says appPid is not the app")
    func appNotRunning() throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateFile = try Self.writeStateFile(Self.sessionsJSON, in: dir)

        let result = SessionsCommand.render(stateFile: stateFile, isApp: { _ in false })

        #expect(result.status == 0)
        let output = try Self.parse(result.output)
        #expect(output["appRunning"] as? Bool == false)
        #expect((output["sessions"] as? [Any])?.count == 3)
    }

    @Test("appRunning is worked out from the file's appPid")
    func appRunningFromAppPid() throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let otherPid = Self.sessionsJSON.replacingOccurrences(of: "\"appPid\" : 40841", with: "\"appPid\" : 51234")
        let stateFile = try Self.writeStateFile(otherPid, in: dir)

        // The check says only 40841 is the app; this file's app is 51234.
        let result = SessionsCommand.render(stateFile: stateFile, isApp: { $0 == Self.appPid })

        #expect(result.status == 0)
        let output = try Self.parse(result.output)
        #expect(output["appRunning"] as? Bool == false)
        #expect((output["appPid"] as? NSNumber)?.int32Value == 51234)
    }

    // MARK: - No file

    @Test("with no file the output is the empty output and the exit status is 0")
    func noFile() throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateFile = dir.appendingPathComponent("sessions.json")

        // A check that says every pid is the app: with no file there is no app pid to check.
        let result = SessionsCommand.render(stateFile: stateFile, isApp: { _ in true })

        #expect(result.status == 0)
        let output = try Self.parse(result.output)
        #expect(Self.same(output, Self.noFileOutput), "output: \(result.output)")
    }

    @Test("with no directory either the output is the empty output and the exit status is 0")
    func noDirectory() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sessions-command-01-02-3-missing-\(UUID().uuidString)", isDirectory: true)
        let stateFile = dir.appendingPathComponent("sessions.json")

        let result = SessionsCommand.render(stateFile: stateFile, isApp: { _ in true })

        #expect(result.status == 0)
        let output = try Self.parse(result.output)
        #expect(Self.same(output, Self.noFileOutput), "output: \(result.output)")
    }

    // MARK: - A file that does not parse

    @Test(
        "a file that does not parse prints the no-file output plus error, and exits 0",
        arguments: [
            "not json at all",
            "{\n  \"appPid\" : 40841,\n  \"sessions\" : [\n    {\n      \"cwd\" : \"/Users/so",  // truncated mid-write
        ])
    func unparseable(_ text: String) throws {
        let dir = try Self.tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateFile = try Self.writeStateFile(text, in: dir)

        let result = SessionsCommand.render(stateFile: stateFile, isApp: { _ in true })

        #expect(result.status == 0)
        var output = try Self.parse(result.output)
        #expect(output["error"] != nil, "no error in: \(result.output)")
        output.removeValue(forKey: "error")
        #expect(Self.same(output, Self.noFileOutput), "output apart from error: \(result.output)")
    }

    // MARK: - AppCheck (real processes)

    /// The `claude-monitor` executable built beside the test bundle, with symlinks resolved.
    static var appExecutable: String {
        Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent("claude-monitor")
            .resolvingSymlinksInPath().path
    }

    /// A live process running the app's executable: `claude-monitor hook`, which waits for its
    /// stdin to close. HOME is a temporary directory so nothing under ~/.claude is touched.
    final class AppProcess {
        let process = Process()
        let stdin = Pipe()
        let home: URL

        init() throws {
            home = try SessionsCommandTests_01_02_epic_claude_monitor_sessions_3.tempDirectory()
            process.executableURL = URL(fileURLWithPath: SessionsCommandTests_01_02_epic_claude_monitor_sessions_3.appExecutable)
            process.arguments = ["hook"]
            process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            process.standardInput = stdin
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        var pid: Int32 { process.processIdentifier }

        /// Ends the process and reaps it.
        func finish() {
            if process.isRunning { process.terminate() }
            try? stdin.fileHandleForWriting.close()
            process.waitUntilExit()
            try? FileManager.default.removeItem(at: home)
        }
    }

    static func spawnSleep() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        return process
    }

    @Test("isApp is true for a live process running the app's executable")
    func liveApp() throws {
        let app = try AppProcess()
        defer { app.finish() }
        #expect(app.process.isRunning)

        #expect(AppCheck.isApp(pid: app.pid, ownPid: getpid(), executable: Self.appExecutable))
    }

    @Test("isApp is false for a dead pid")
    func deadPid() throws {
        let app = try AppProcess()
        let pid = app.pid
        app.finish()
        #expect(kill(pid, 0) == -1, "pid \(pid) is still alive")

        #expect(!AppCheck.isApp(pid: pid, ownPid: getpid(), executable: Self.appExecutable))
        #expect(!AppCheck.isApp(pid: pid, ownPid: getpid()))
    }

    @Test("isApp is false for ownPid, even when that process runs the app's executable")
    func ownPid() throws {
        let app = try AppProcess()
        defer { app.finish() }
        // Control: the same process with another ownPid is the app.
        #expect(AppCheck.isApp(pid: app.pid, ownPid: getpid(), executable: Self.appExecutable))

        #expect(!AppCheck.isApp(pid: app.pid, ownPid: app.pid, executable: Self.appExecutable))
    }

    @Test("isApp is false for a live process running another executable")
    func liveOtherExecutable() throws {
        let sleeper = try Self.spawnSleep()
        defer {
            sleeper.terminate()
            sleeper.waitUntilExit()
        }
        // Control: the pid is alive, so a check that only tests liveness says true here.
        #expect(kill(sleeper.processIdentifier, 0) == 0)

        #expect(!AppCheck.isApp(pid: sleeper.processIdentifier, ownPid: getpid(), executable: Self.appExecutable))
    }
}
