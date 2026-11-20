// Independent tests: 01-03-epic-install Story 1
// "Settings merge and removal" — integration criterion (the built binary).
// Boundary: the debug `claude-monitor` built beside the test bundle, run as
//   `claude-monitor install-hooks` with HOME set to a temporary directory. It resolves the
//   settings file as $HOME/.claude/settings.json, writes the command
//   `[ -x "P" ] && "P" hook; exit 0` with P = $HOME/.local/bin/claude-monitor expanded, and on
//   error exits non-zero with the thrown message on stderr.
// Stored state read: $HOME/.claude/settings.json and backups beside it.
// $HOME/.claude/monitor/ is created before each run. The tests fail, not skip, when the
// binary is missing.

import Foundation
import Testing

@testable import MonitorCore

private enum S0103Story1Integration {
    typealias H = S0103Story1

    static var executable: URL {
        Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent("claude-monitor")
    }

    static func requireExecutable() throws {
        try #require(
            FileManager.default.isExecutableFile(atPath: executable.path),
            "claude-monitor is not built at \(executable.path)")
    }

    /// A temporary HOME holding `.claude/settings.json` with the fixture's bytes (mode 0600)
    /// and an empty `.claude/monitor/`.
    static func home(with fixture: String) throws -> (home: URL, settings: URL) {
        let home = try H.makeTempDir()
        let claude = home.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(
            at: claude.appendingPathComponent("monitor", isDirectory: true), withIntermediateDirectories: true)
        let settings = claude.appendingPathComponent("settings.json")
        try H.fixtureData(fixture).write(to: settings)
        try H.setMode(settings, 0o600)
        return (home, settings)
    }

    /// The events `claude-monitor install-hooks` registers: the three subagent events plus
    /// `Stop` (01-04 Story 15, criterion 3).
    static let cliEvents = H.events + ["Stop"]

    /// `H.installIssues` for a given list of events: the ways `actual` differs from
    /// "`original` with every matching command removed and exactly one new group per event
    /// in `events` holding `command`". Empty when it matches.
    static func installIssues(
        actual: [String: Any], original: [String: Any], command: String, events: [String]
    ) -> [String] {
        var issues: [String] = []
        var actualRest = actual
        actualRest.removeValue(forKey: "hooks")
        var originalRest = original
        originalRest.removeValue(forKey: "hooks")
        if !H.equal(actualRest, originalRest) {
            issues.append("keys other than hooks differ:\n\(H.describe(actualRest))\nexpected\n\(H.describe(originalRest))")
        }
        guard let actualHooks = actual["hooks"] as? [String: Any] else {
            return issues + ["hooks is not an object"]
        }
        let expectedHooks = (H.stripped(original)["hooks"] as? [String: Any]) ?? [:]
        let expectedKeys = Set(expectedHooks.keys).union(events)
        if Set(actualHooks.keys) != expectedKeys {
            issues.append("events \(actualHooks.keys.sorted()) expected \(expectedKeys.sorted())")
        }
        for (event, value) in expectedHooks where !events.contains(event) {
            if !H.equal(actualHooks[event] ?? NSNull(), value) {
                issues.append("\(event) changed: \(H.describe(actualHooks[event] ?? NSNull()))")
            }
        }
        let group = H.newGroup(command)
        for event in events {
            guard let groups = actualHooks[event] as? [[String: Any]] else {
                issues.append("\(event) is not an array of groups")
                continue
            }
            let nonEmpty = groups.filter { !(($0["hooks"] as? [Any])?.isEmpty ?? false) }
            let added = nonEmpty.filter { H.equal($0, group) }
            if added.count != 1 {
                issues.append("\(event) holds \(added.count) new groups: \(H.describe(groups))")
            }
            let rest = nonEmpty.filter { !H.equal($0, group) }
            let expected = (expectedHooks[event] as? [[String: Any]]) ?? []
            if !H.equal(rest, expected) {
                issues.append("\(event) other groups \(H.describe(rest)) expected \(H.describe(expected))")
            }
        }
        return issues
    }

    /// Runs `claude-monitor <arguments>` with HOME set, returning exit status and stderr.
    static func run(_ arguments: [String], home: URL) throws -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let err = Pipe()
        process.standardError = err
        try process.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

@Suite("01-03 Story 1: claude-monitor install-hooks binary", .serialized)
struct SettingsHooksStory1IntegrationTests {
    fileprivate typealias I = S0103Story1Integration
    typealias H = S0103Story1

    // MARK: Criterion 7

    @Test("install-hooks given an invalid settings file exits non-zero, prints the error to stderr and leaves the file unchanged", arguments: ["malformed", "hooks-array"])
    func installHooksInvalidExitsNonZero(fixture: String) throws {
        try I.requireExecutable()
        let (home, settings) = try I.home(with: fixture)
        defer { try? FileManager.default.removeItem(at: home) }
        try H.setPastMtime(settings)
        let originalBytes = try H.fixtureData(fixture)

        let result = try I.run(["install-hooks"], home: home)

        #expect(result.status != 0)
        #expect(!result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(try Data(contentsOf: settings) == originalBytes)
        #expect(try H.isPast(settings))
        #expect(H.anyBackupNames(in: settings.deletingLastPathComponent()).isEmpty)

        // The message printed is the one the library throws for the same file.
        var thrown: Error?
        do {
            _ = try SettingsHooks.install(
                settings: settings, command: H.command,
                monitorDir: settings.deletingLastPathComponent().appendingPathComponent("monitor"))
        } catch {
            thrown = error
        }
        let error = try #require(thrown)
        #expect(
            result.stderr.contains(String(describing: error)) || result.stderr.contains(error.localizedDescription),
            "stderr: \(result.stderr)\nthrown: \(H.message(error))")
    }

    // MARK: Boundary: the command written from HOME

    // 01-04 Story 15, criterion 3: install-hooks also registers Stop, so the CLI adds four groups.
    @Test("install-hooks writes one group for each of SubagentStart, SubagentStop, SessionEnd and Stop holding [ -x \"P\" ] && \"P\" hook; exit 0 with P = $HOME/.local/bin/claude-monitor")
    func installHooksWritesCommandFromHome() throws {
        try I.requireExecutable()
        let (home, settings) = try I.home(with: "current")
        defer { try? FileManager.default.removeItem(at: home) }
        let p = home.path + "/.local/bin/claude-monitor"
        let command = "[ -x \"\(p)\" ] && \"\(p)\" hook; exit 0"

        let result = try I.run(["install-hooks"], home: home)

        #expect(result.status == 0, "stderr: \(result.stderr)")
        let actual = try H.parseFile(settings)
        let issues = I.installIssues(
            actual: actual, original: try H.parse(H.fixtureData("current")), command: command,
            events: I.cliEvents)
        #expect(issues.isEmpty, "\(issues.joined(separator: "\n"))")
        #expect(try H.mode(settings) == 0o600)
    }
}
