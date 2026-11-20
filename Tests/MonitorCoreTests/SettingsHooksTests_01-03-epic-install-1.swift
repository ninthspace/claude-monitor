// Independent tests: 01-03-epic-install Story 1
// "Settings merge and removal" — unit criteria.
// Boundary (MonitorCore):
//   SettingsHooks.install(settings: URL, command: String, monitorDir: URL,
//                         beforeReplace: () -> Void = {}) throws -> Bool   (true when it wrote)
//   SettingsHooks.uninstall(settings: URL, monitorDir: URL) throws -> Bool
//   SettingsHooks.installed(settings: URL) -> Bool
//   SettingsHooks.hookCommand(binary: String) -> String   (the command builder; name chosen here)
// `beforeReplace` is the seam between the read and the replace.
// Stored state read: the settings file (or its symlink target), backups named
//   `<target>.claude-monitor-backup-<yyyyMMdd-HHmmss-SSS>` beside the target, and the marker
//   `<monitorDir>/hooks-installed-at` (existence, bytes and mtime only; its content is left open).
// Each event's new group is `{"hooks": [{"type": "command", "command": <command>}]}` with no
// other key. A command matches when it contains `claude-monitor" hook` or `claude-monitor hook`.
// Where a group or event in the input is emptied by removing matching commands, install may
// keep or drop the empty group (not asserted); uninstall must drop emptied groups and event keys.
// The position of the new group among an event's groups is left open.
// Fixtures come from Fixtures/settings/ and are copied into temporary directories; they are
// never changed. The fixtures hold no dates; no clock is frozen.

import Foundation
import Testing

@testable import MonitorCore

/// Helpers for the 01-03 Story 1 tests. Namespaced so they cannot collide with other files.
enum S0103Story1 {
    static let events = ["SubagentStart", "SubagentStop", "SessionEnd"]
    static let binary = "/Users/example/.local/bin/claude-monitor"
    static var command: String { hookCommand(binary) }

    /// `[ -x "P" ] && "P" hook; exit 0`.
    static func hookCommand(_ binary: String) -> String {
        "[ -x \"\(binary)\" ] && \"\(binary)\" hook; exit 0"
    }

    static func newGroup(_ command: String = command) -> [String: Any] {
        ["hooks": [["type": "command", "command": command]]]
    }

    /// The fixtures install accepts, with the story's six first and this file's near-miss last.
    static let validFixtures = [
        "current", "no-hooks", "old-path", "mixed-group", "start-only", "stop-only",
        "near-miss-01-03-epic-install-1",
    ]
    static let invalidFixtures = ["malformed", "comment", "hooks-array", "event-string"]

    /// 2023-11-14T22:13:20Z, set as an mtime to show that a later call did not write.
    static let pastDate = Date(timeIntervalSince1970: 1_700_000_000)

    static var fixturesSettings: URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
            .appendingPathComponent("settings", isDirectory: true)
    }

    static func fixtureURL(_ name: String) -> URL {
        fixturesSettings.appendingPathComponent(name + ".json")
    }

    static func fixtureData(_ name: String) throws -> Data {
        try Data(contentsOf: fixtureURL(name))
    }

    static func parse(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func parseFile(_ url: URL) throws -> [String: Any] {
        try parse(Data(contentsOf: url))
    }

    /// A fresh temporary directory, created, with symlinks in its path resolved.
    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-01-03-1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }

    struct Place {
        let root: URL
        let settings: URL
        let monitor: URL
        var marker: URL { monitor.appendingPathComponent("hooks-installed-at") }
    }

    /// A temporary layout `root/claude/settings.json` (the fixture's bytes, mode 0600, or absent
    /// when `fixture` is nil) and an existing `root/monitor/`.
    static func place(_ fixture: String?) throws -> Place {
        let root = try makeTempDir()
        let claude = root.appendingPathComponent("claude", isDirectory: true)
        let monitor = root.appendingPathComponent("monitor", isDirectory: true)
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: monitor, withIntermediateDirectories: true)
        let settings = claude.appendingPathComponent("settings.json")
        if let fixture {
            try fixtureData(fixture).write(to: settings)
            try setMode(settings, 0o600)
        }
        return Place(root: root, settings: settings, monitor: monitor)
    }

    static func setMode(_ url: URL, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: url.path)
    }

    static func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let value = try #require(attributes[.posixPermissions] as? NSNumber)
        return value.intValue & 0o777
    }

    static func setPastMtime(_ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: pastDate], ofItemAtPath: url.path)
    }

    static func mtime(_ url: URL) throws -> Date {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.modificationDate] as? Date)
    }

    static func isPast(_ url: URL) throws -> Bool {
        abs(try mtime(url).timeIntervalSince(pastDate)) < 0.001
    }

    /// Backups of `target` with exactly the story's name pattern, sorted by name.
    static func backups(of target: URL) -> [URL] {
        let dir = target.deletingLastPathComponent()
        let prefix = target.lastPathComponent + ".claude-monitor-backup-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { name in
            guard name.hasPrefix(prefix) else { return false }
            let stamp = String(name.dropFirst(prefix.count))
            return stamp.range(of: #"^[0-9]{8}-[0-9]{6}-[0-9]{3}$"#, options: .regularExpression) != nil
        }.sorted().map { dir.appendingPathComponent($0) }
    }

    /// Every file in `dir` whose name mentions a claude-monitor backup, whatever its pattern.
    static func anyBackupNames(in dir: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.contains("claude-monitor-backup") }.sorted()
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func equal(_ a: Any, _ b: Any) -> Bool {
        NSArray(array: [a]).isEqual(to: [b])
    }

    static func describe(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return String(describing: value) }
        return String(decoding: data, as: UTF8.self)
    }

    static func isMatch(_ command: Any?) -> Bool {
        guard let text = command as? String else { return false }
        return text.contains("claude-monitor\" hook") || text.contains("claude-monitor hook")
    }

    /// `root` with every matching command removed, and the groups and event keys that removal
    /// emptied removed. A root with no `hooks` object is returned unchanged.
    static func stripped(_ root: [String: Any]) -> [String: Any] {
        guard let hooks = root["hooks"] as? [String: Any] else { return root }
        var result = root
        var newHooks: [String: Any] = [:]
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else {
                newHooks[event] = value
                continue
            }
            var kept: [[String: Any]] = []
            for group in groups {
                guard let entries = group["hooks"] as? [[String: Any]] else {
                    kept.append(group)
                    continue
                }
                let remaining = entries.filter { !isMatch($0["command"]) }
                if remaining.isEmpty && !entries.isEmpty { continue }
                var copy = group
                copy["hooks"] = remaining
                kept.append(copy)
            }
            if kept.isEmpty && !groups.isEmpty { continue }
            newHooks[event] = kept
        }
        result["hooks"] = newHooks
        return result
    }

    /// The wrong merge the control names: the new groups appended, nothing removed.
    static func appendOnly(_ original: [String: Any], command: String = command) -> [String: Any] {
        var result = original
        var hooks = (original["hooks"] as? [String: Any]) ?? [:]
        for event in events {
            hooks[event] = ((hooks[event] as? [[String: Any]]) ?? []) + [newGroup(command)]
        }
        result["hooks"] = hooks
        return result
    }

    /// A merge the criterion accepts: matches removed, one new group appended per event.
    static func correctMerge(_ original: [String: Any], command: String = command) -> [String: Any] {
        appendOnly(stripped(original), command: command)
    }

    /// The ways `actual` differs from "`original` with every matching command removed and
    /// exactly one new group per event holding `command`". Empty when it matches.
    static func installIssues(
        actual: [String: Any], original: [String: Any], command: String = command
    ) -> [String] {
        var issues: [String] = []
        var actualRest = actual
        actualRest.removeValue(forKey: "hooks")
        var originalRest = original
        originalRest.removeValue(forKey: "hooks")
        if !equal(actualRest, originalRest) {
            issues.append("keys other than hooks differ:\n\(describe(actualRest))\nexpected\n\(describe(originalRest))")
        }
        guard let actualHooks = actual["hooks"] as? [String: Any] else {
            return issues + ["hooks is not an object"]
        }
        let expectedHooks = (stripped(original)["hooks"] as? [String: Any]) ?? [:]
        let expectedKeys = Set(expectedHooks.keys).union(events)
        if Set(actualHooks.keys) != expectedKeys {
            issues.append("events \(actualHooks.keys.sorted()) expected \(expectedKeys.sorted())")
        }
        for (event, value) in expectedHooks where !events.contains(event) {
            if !equal(actualHooks[event] ?? NSNull(), value) {
                issues.append("\(event) changed: \(describe(actualHooks[event] ?? NSNull()))")
            }
        }
        let group = newGroup(command)
        for event in events {
            guard let groups = actualHooks[event] as? [[String: Any]] else {
                issues.append("\(event) is not an array of groups")
                continue
            }
            let nonEmpty = groups.filter { !(($0["hooks"] as? [Any])?.isEmpty ?? false) }
            let added = nonEmpty.filter { equal($0, group) }
            if added.count != 1 {
                issues.append("\(event) holds \(added.count) new groups: \(describe(groups))")
            }
            let rest = nonEmpty.filter { !equal($0, group) }
            let expected = (expectedHooks[event] as? [[String: Any]]) ?? []
            if !equal(rest, expected) {
                issues.append("\(event) other groups \(describe(rest)) expected \(describe(expected))")
            }
        }
        return issues
    }

    /// The message an error shows, in both of its common forms.
    static func message(_ error: Error) -> String {
        String(describing: error) + "\n" + error.localizedDescription
    }

    final class Counter {
        var value = 0
    }
}

@Suite("01-03 Story 1: settings merge and removal", .serialized)
struct SettingsHooksStory1Tests {
    typealias H = S0103Story1

    // MARK: Criterion 1 (fixture set; [manual], checked here as a precondition)

    @Test("Fixtures/settings holds the ten named files; the six valid ones parse and the four invalid ones are invalid as named")
    func fixtureSetIsPresent() throws {
        for name in H.validFixtures {
            let parsed = try H.parse(H.fixtureData(name))
            #expect(!parsed.isEmpty, "\(name)")
        }
        for name in ["malformed", "comment"] {
            let data = try H.fixtureData(name)
            #expect((try? JSONSerialization.jsonObject(with: data)) == nil, "\(name) parses")
        }
        #expect(String(decoding: try H.fixtureData("comment"), as: UTF8.self).contains("//"))
        #expect(try H.parse(H.fixtureData("hooks-array"))["hooks"] is [Any])
        let eventString = try H.parse(H.fixtureData("event-string"))["hooks"] as? [String: Any]
        #expect(eventString?["SubagentStart"] is String)
        let current = try H.parse(H.fixtureData("current"))
        #expect(current["$schema"] as? String == "https://json.schemastore.org/claude-code-settings.json")
        let currentHooks = try #require(current["hooks"] as? [String: Any])
        #expect(Set(currentHooks.keys) == ["UserPromptSubmit", "PostToolUse", "Notification"])
    }

    @Test("The command builder gives [ -x \"P\" ] && \"P\" hook; exit 0")
    func hookCommandShape() {
        let p = "/Users/example/.local/bin/claude-monitor"
        #expect(SettingsHooks.hookCommand(binary: p) == "[ -x \"\(p)\" ] && \"\(p)\" hook; exit 0")
    }

    // MARK: Criterion 2

    @Test("For each fixture, install gives the parsed input with every matching command removed and exactly one new group per event; mixed-group keeps the user's command in its group")
    func installMergesEachFixture() throws {
        for name in H.validFixtures {
            let place = try H.place(name)
            defer { try? FileManager.default.removeItem(at: place.root) }
            let original = try H.parse(H.fixtureData(name))

            let wrote = try SettingsHooks.install(
                settings: place.settings, command: H.command, monitorDir: place.monitor)

            #expect(wrote, "\(name)")
            let actual = try H.parseFile(place.settings)
            let issues = H.installIssues(actual: actual, original: original)
            #expect(issues.isEmpty, "\(name): \(issues.joined(separator: "\n"))")

            if name == "mixed-group" {
                let stops = try #require((actual["hooks"] as? [String: Any])?["SubagentStop"] as? [[String: Any]])
                let userGroup: [String: Any] = ["hooks": [["type": "command", "command": "/usr/bin/true"]]]
                #expect(stops.contains { H.equal($0, userGroup) }, "\(H.describe(stops))")
            }
        }
    }

    @Test("Control: an append-only merge (matches not removed) fails the install check on old-path, and a correct merge passes it")
    func appendOnlyMergeFailsOldPath() throws {
        let original = try H.parse(H.fixtureData("old-path"))
        #expect(!H.installIssues(actual: H.appendOnly(original), original: original).isEmpty)
        #expect(H.installIssues(actual: H.correctMerge(original), original: original).isEmpty)
        // The same check rejects an install that left mixed-group's claude-monitor command.
        let mixed = try H.parse(H.fixtureData("mixed-group"))
        #expect(!H.installIssues(actual: H.appendOnly(mixed), original: mixed).isEmpty)
    }

    // MARK: Criterion 3

    @Test("A second install over the result returns false, leaves bytes and mtime unchanged and writes no backup")
    func secondInstallWritesNothing() throws {
        for name in H.validFixtures {
            let place = try H.place(name)
            defer { try? FileManager.default.removeItem(at: place.root) }
            _ = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)
            try H.setPastMtime(place.settings)
            let bytes = try Data(contentsOf: place.settings)
            let backups = H.anyBackupNames(in: place.settings.deletingLastPathComponent())

            let wrote = try SettingsHooks.install(
                settings: place.settings, command: H.command, monitorDir: place.monitor)

            #expect(!wrote, "\(name)")
            #expect(try Data(contentsOf: place.settings) == bytes, "\(name)")
            #expect(try H.isPast(place.settings), "\(name) mtime changed")
            #expect(H.anyBackupNames(in: place.settings.deletingLastPathComponent()) == backups, "\(name)")
        }
    }

    // MARK: Criterion 4

    @Test("The first install writes one backup holding the original bytes with mode 0600 and keeps the settings mode 0600")
    func firstInstallBacksUpAndKeepsMode() throws {
        for name in H.validFixtures {
            let place = try H.place(name)
            defer { try? FileManager.default.removeItem(at: place.root) }
            let originalBytes = try H.fixtureData(name)

            _ = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)

            let backups = H.backups(of: place.settings)
            #expect(backups.count == 1, "\(name): \(H.anyBackupNames(in: place.settings.deletingLastPathComponent()))")
            #expect(H.anyBackupNames(in: place.settings.deletingLastPathComponent()).count == backups.count)
            if let backup = backups.first {
                #expect(try Data(contentsOf: backup) == originalBytes, "\(name)")
                #expect(try H.mode(backup) == 0o600, "\(name) backup mode")
            }
            #expect(try H.mode(place.settings) == 0o600, "\(name) settings mode")
        }
    }

    @Test("Install through a symlink writes the target, leaves the link a symlink to the same target, backs up beside the target and keeps 0600")
    func installWritesThroughSymlink() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("claude", isDirectory: true)
        let elsewhere = root.appendingPathComponent("dotfiles", isDirectory: true)
        let monitor = root.appendingPathComponent("monitor", isDirectory: true)
        for dir in [claude, elsewhere, monitor] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let target = elsewhere.appendingPathComponent("real-settings.json")
        let link = claude.appendingPathComponent("settings.json")
        let originalBytes = try H.fixtureData("current")
        try originalBytes.write(to: target)
        try H.setMode(target, 0o600)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)

        let wrote = try SettingsHooks.install(settings: link, command: H.command, monitorDir: monitor)

        #expect(wrote)
        let linkAttributes = try FileManager.default.attributesOfItem(atPath: link.path)
        #expect(linkAttributes[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        let actual = try H.parseFile(target)
        let issues = H.installIssues(actual: actual, original: try H.parse(originalBytes))
        #expect(issues.isEmpty, "\(issues.joined(separator: "\n"))")
        #expect(try H.mode(target) == 0o600)
        let backups = H.backups(of: target)
        #expect(backups.count == 1)
        if let backup = backups.first {
            #expect(try Data(contentsOf: backup) == originalBytes)
            #expect(try H.mode(backup) == 0o600)
        }
        #expect(H.anyBackupNames(in: claude).isEmpty)
    }

    @Test("Install writes sorted keys, pretty printed, with no escaped slashes")
    func installWritesSortedPrettyUnescaped() throws {
        let place = try H.place("current")
        defer { try? FileManager.default.removeItem(at: place.root) }

        _ = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)

        let text = try String(contentsOf: place.settings, encoding: .utf8)
        #expect(!text.contains("\\/"))
        #expect(text.contains("https://json.schemastore.org/claude-code-settings.json"))
        // Pretty printed: one key per line, indented.
        let lines = text.split(separator: "\n")
        #expect(lines.count > 20)
        #expect(lines.contains { $0.hasPrefix("  \"") })
        // Sorted keys, top level and inside `hooks`, by order of first appearance.
        func ordered(_ keys: [String]) -> Bool {
            let positions = keys.compactMap { text.range(of: "\"\($0)\"")?.lowerBound }
            return positions.count == keys.count && positions == positions.sorted()
        }
        let top = ["$schema", "effortLevel", "env", "exampleCount", "exampleRate", "hooks", "permissions", "theme"]
        #expect(ordered(top), "top-level keys not sorted:\n\(text)")
        let events = ["Notification", "PostToolUse", "SessionEnd", "SubagentStart", "SubagentStop", "UserPromptSubmit"]
        #expect(ordered(events), "event keys not sorted:\n\(text)")
        // Inside PostToolUse's group, "hooks" sorts before "matcher"; inside an entry, "command"
        // sorts before "type".
        let postStart = try #require(text.range(of: "\"PostToolUse\""))
        let postEnd = try #require(text.range(of: "\"SessionEnd\""))
        try #require(postStart.upperBound < postEnd.lowerBound)
        let post = text[postStart.upperBound..<postEnd.lowerBound]
        let matcher = try #require(post.range(of: "\"matcher\""))
        let groupHooks = try #require(post.range(of: "\"hooks\""))
        #expect(groupHooks.lowerBound < matcher.lowerBound, "group keys not sorted:\n\(post)")
        let firstCommand = try #require(text.range(of: "\"command\""))
        let firstType = try #require(text.range(of: "\"type\""))
        #expect(firstCommand.lowerBound < firstType.lowerBound)
    }

    @Test("hooks-installed-at is written by the first install, and a reinstall after a manual hook removal keeps it")
    func markerKeptAcrossReinstall() throws {
        let place = try H.place("current")
        defer { try? FileManager.default.removeItem(at: place.root) }
        #expect(!H.exists(place.marker))

        _ = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)
        #expect(H.exists(place.marker))
        try H.setPastMtime(place.marker)
        let markerBytes = try Data(contentsOf: place.marker)

        // The user removes the hooks by hand: the file is back to its original content.
        try H.fixtureData("current").write(to: place.settings)
        #expect(!SettingsHooks.installed(settings: place.settings))

        let wrote = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)

        #expect(wrote)
        #expect(SettingsHooks.installed(settings: place.settings))
        #expect(try Data(contentsOf: place.marker) == markerBytes)
        #expect(try H.isPast(place.marker), "hooks-installed-at was rewritten")
    }

    @Test("An install that writes leaves an existing hooks-installed-at untouched")
    func existingMarkerNotRewritten() throws {
        let place = try H.place("no-hooks")
        defer { try? FileManager.default.removeItem(at: place.root) }
        let earlier = Data("earlier marker\n".utf8)
        try earlier.write(to: place.marker)
        try H.setPastMtime(place.marker)

        let wrote = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)

        #expect(wrote)
        #expect(try Data(contentsOf: place.marker) == earlier)
        #expect(try H.isPast(place.marker))
    }

    // MARK: Criterion 5

    @Test("When beforeReplace changes the file once, install re-reads and merges into the new content, keeping the change")
    func changeBeforeReplaceIsMerged() throws {
        let place = try H.place("current")
        defer { try? FileManager.default.removeItem(at: place.root) }
        var changed = try H.parse(H.fixtureData("current"))
        changed["theme"] = "light"
        changed["addedDuringInstall"] = "by another writer"
        let changedBytes = try JSONSerialization.data(withJSONObject: changed, options: [.prettyPrinted])
        let counter = H.Counter()

        let wrote = try SettingsHooks.install(
            settings: place.settings, command: H.command, monitorDir: place.monitor,
            beforeReplace: {
                counter.value += 1
                if counter.value == 1 { try? changedBytes.write(to: place.settings) }
            })

        #expect(wrote)
        #expect(counter.value >= 2)
        let actual = try H.parseFile(place.settings)
        #expect(actual["theme"] as? String == "light")
        #expect(actual["addedDuringInstall"] as? String == "by another writer")
        let issues = H.installIssues(actual: actual, original: changed)
        #expect(issues.isEmpty, "\(issues.joined(separator: "\n"))")
    }

    @Test("When beforeReplace changes the file on every attempt, install throws after 3 attempts")
    func changeEveryAttemptThrows() throws {
        let place = try H.place("current")
        defer { try? FileManager.default.removeItem(at: place.root) }
        let original = try H.parse(H.fixtureData("current"))
        let counter = H.Counter()

        var threw = false
        do {
            _ = try SettingsHooks.install(
                settings: place.settings, command: H.command, monitorDir: place.monitor,
                beforeReplace: {
                    counter.value += 1
                    var changed = original
                    changed["changeCount"] = counter.value
                    changed["padding"] = String(repeating: "x", count: counter.value)
                    if let data = try? JSONSerialization.data(withJSONObject: changed, options: [.prettyPrinted]) {
                        try? data.write(to: place.settings)
                    }
                })
        } catch {
            threw = true
        }

        #expect(threw)
        #expect(counter.value == 3)
    }

    // MARK: Criterion 6

    @Test("Each invalid fixture makes install and uninstall throw an error naming the problem, leaving the file byte-identical with no backup")
    func invalidInputsThrow() throws {
        for name in H.invalidFixtures {
            let place = try H.place(name)
            defer { try? FileManager.default.removeItem(at: place.root) }
            let originalBytes = try H.fixtureData(name)
            try H.setPastMtime(place.settings)

            var messages: [String] = []
            do {
                _ = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)
                Issue.record("install did not throw for \(name)")
            } catch {
                messages.append(H.message(error))
            }
            do {
                _ = try SettingsHooks.uninstall(settings: place.settings, monitorDir: place.monitor)
                Issue.record("uninstall did not throw for \(name)")
            } catch {
                messages.append(H.message(error))
            }

            #expect(try Data(contentsOf: place.settings) == originalBytes, "\(name)")
            #expect(try H.isPast(place.settings), "\(name) mtime changed")
            #expect(H.anyBackupNames(in: place.settings.deletingLastPathComponent()).isEmpty, "\(name)")
            for message in messages {
                #expect(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(name)")
                switch name {
                case "hooks-array": #expect(message.contains("hooks"), "\(name): \(message)")
                case "event-string": #expect(message.contains("SubagentStart"), "\(name): \(message)")
                default: break
                }
            }
        }
    }

    // MARK: Criterion 8

    @Test("A missing settings file makes install create it holding only the three groups, mode 0600")
    func missingSettingsIsCreated() throws {
        let place = try H.place(nil)
        defer { try? FileManager.default.removeItem(at: place.root) }
        #expect(!H.exists(place.settings))

        let wrote = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)

        #expect(wrote)
        let actual = try H.parseFile(place.settings)
        var hooks: [String: Any] = [:]
        for event in H.events { hooks[event] = [H.newGroup()] }
        let expected: [String: Any] = ["hooks": hooks]
        #expect(H.equal(actual, expected), "\(H.describe(actual))")
        #expect(try H.mode(place.settings) == 0o600)
    }

    // MARK: Criterion 9

    @Test("Uninstall over each installed result gives back the parsed input without matches, writes a backup, keeps 0600, removes hooks-installed-at; a second uninstall returns false and writes nothing")
    func uninstallRestoresOriginal() throws {
        for name in H.validFixtures {
            let place = try H.place(name)
            defer { try? FileManager.default.removeItem(at: place.root) }
            let original = try H.parse(H.fixtureData(name))
            _ = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)
            #expect(H.exists(place.marker), "\(name)")
            let installedBytes = try Data(contentsOf: place.settings)
            let backupsBefore = H.backups(of: place.settings)
            // Backups are named to the millisecond; keep the uninstall's apart from the install's.
            Thread.sleep(forTimeInterval: 0.01)

            let removed = try SettingsHooks.uninstall(settings: place.settings, monitorDir: place.monitor)

            #expect(removed, "\(name)")
            let actual = try H.parseFile(place.settings)
            let expected = H.stripped(original)
            #expect(H.equal(actual, expected), "\(name):\n\(H.describe(actual))\nexpected\n\(H.describe(expected))")
            let newBackups = H.backups(of: place.settings).filter { !backupsBefore.contains($0) }
            #expect(newBackups.count == 1, "\(name)")
            if let backup = newBackups.first {
                #expect(try Data(contentsOf: backup) == installedBytes, "\(name)")
            }
            #expect(try H.mode(place.settings) == 0o600, "\(name)")
            #expect(!H.exists(place.marker), "\(name) hooks-installed-at kept")

            if name == "mixed-group" {
                let stops = try #require((actual["hooks"] as? [String: Any])?["SubagentStop"] as? [[String: Any]])
                let userGroup: [String: Any] = ["hooks": [["type": "command", "command": "/usr/bin/true"]]]
                #expect(stops.count == 1 && H.equal(stops[0], userGroup), "\(H.describe(stops))")
            }

            try H.setPastMtime(place.settings)
            let bytes = try Data(contentsOf: place.settings)
            let backups = H.anyBackupNames(in: place.settings.deletingLastPathComponent())

            let again = try SettingsHooks.uninstall(settings: place.settings, monitorDir: place.monitor)

            #expect(!again, "\(name)")
            #expect(try Data(contentsOf: place.settings) == bytes, "\(name)")
            #expect(try H.isPast(place.settings), "\(name) mtime changed")
            #expect(H.anyBackupNames(in: place.settings.deletingLastPathComponent()) == backups, "\(name)")
        }
    }

    @Test("Uninstall through a symlink writes the target, leaves the link a symlink and keeps 0600")
    func uninstallKeepsSymlink() throws {
        let root = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("claude", isDirectory: true)
        let elsewhere = root.appendingPathComponent("dotfiles", isDirectory: true)
        let monitor = root.appendingPathComponent("monitor", isDirectory: true)
        for dir in [claude, elsewhere, monitor] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let target = elsewhere.appendingPathComponent("real-settings.json")
        let link = claude.appendingPathComponent("settings.json")
        try H.fixtureData("old-path").write(to: target)
        try H.setMode(target, 0o600)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        _ = try SettingsHooks.install(settings: link, command: H.command, monitorDir: monitor)
        let backupsBefore = H.backups(of: target)
        Thread.sleep(forTimeInterval: 0.01)

        let removed = try SettingsHooks.uninstall(settings: link, monitorDir: monitor)

        #expect(removed)
        let linkAttributes = try FileManager.default.attributesOfItem(atPath: link.path)
        #expect(linkAttributes[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        let expected = H.stripped(try H.parse(H.fixtureData("old-path")))
        #expect(H.equal(try H.parseFile(target), expected))
        #expect(try H.mode(target) == 0o600)
        #expect(H.backups(of: target).filter { !backupsBefore.contains($0) }.count == 1)
        #expect(H.anyBackupNames(in: claude).isEmpty)
    }

    // MARK: Criterion 10

    @Test("installed is true for each installed result and false for no-hooks, start-only, stop-only, the near-miss file and each uninstalled result")
    func installedReport() throws {
        for name in ["no-hooks", "start-only", "stop-only", "near-miss-01-03-epic-install-1"] {
            let place = try H.place(name)
            defer { try? FileManager.default.removeItem(at: place.root) }
            #expect(!SettingsHooks.installed(settings: place.settings), "\(name)")
        }
        for name in H.validFixtures {
            let place = try H.place(name)
            defer { try? FileManager.default.removeItem(at: place.root) }
            _ = try SettingsHooks.install(settings: place.settings, command: H.command, monitorDir: place.monitor)
            #expect(SettingsHooks.installed(settings: place.settings), "\(name) installed")
            Thread.sleep(forTimeInterval: 0.01)
            _ = try SettingsHooks.uninstall(settings: place.settings, monitorDir: place.monitor)
            #expect(!SettingsHooks.installed(settings: place.settings), "\(name) uninstalled")
        }
    }

    @Test("Floor: installed is true for a file holding claude-monitor hook entries for both SubagentStart and SubagentStop at another path")
    func installedFloorOldPath() throws {
        let place = try H.place("old-path")
        defer { try? FileManager.default.removeItem(at: place.root) }
        #expect(SettingsHooks.installed(settings: place.settings))
    }
}
