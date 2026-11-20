import Foundation
import Testing

@testable import MonitorCore

@Suite("Background tasks from the Stop hook")
struct BackgroundTasksTests {
    static func tempStore() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("subagents", isDirectory: true)
    }

    static func fixtureLines() -> [Data] {
        let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent("hooks/stop-turn.jsonl")
        return try! String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { Data($0.utf8) }
    }

    static let session = "00000000-0000-4000-8000-000000000009"
    static let now = Date(timeIntervalSince1970: 1_795_167_000)

    @Test("Stop records the running tasks, then removes the record when none run (the captured two turns)")
    func replayTurns() throws {
        let store = try Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.deletingLastPathComponent()) }
        let lines = Self.fixtureLines()
        #expect(lines.count == 2)
        #expect(HookHandler.handle(stdin: lines[0], store: store, now: Self.now) == .background(1))
        let record = store.appendingPathComponent(Self.session).appendingPathComponent(HookHandler.backgroundName)
        #expect(FileManager.default.fileExists(atPath: record.path))
        #expect(SubagentCounter.backgroundTasks(store: store, sessionId: Self.session) == ["Sleep 25 seconds in background"])
        #expect(HookHandler.handle(stdin: lines[1], store: store, now: Self.now) == .background(0))
        #expect(!FileManager.default.fileExists(atPath: record.path))
        #expect(SubagentCounter.backgroundTasks(store: store, sessionId: Self.session).isEmpty)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: store.appendingPathComponent(Self.session).path)) ?? []
        #expect(!leftovers.contains { $0.hasPrefix(HookHandler.tempPrefix) })
    }

    @Test("Only running shells are recorded; a payload without background_tasks or with an unsafe session id is ignored")
    func filtersAndIgnores() throws {
        let store = try Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.deletingLastPathComponent()) }
        func payload(_ fields: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: fields) }
        let mixed = payload(["hook_event_name": "Stop", "session_id": "s1", "background_tasks": [
            ["type": "shell", "status": "running", "description": "Dev server", "command": "npm run dev"],
            ["type": "shell", "status": "completed", "description": "Old", "command": "true"],
            ["type": "agent", "status": "running", "description": "Explore the code"],
        ]])
        #expect(HookHandler.handle(stdin: mixed, store: store, now: Self.now) == .background(1))
        #expect(SubagentCounter.backgroundTasks(store: store, sessionId: "s1") == ["Dev server"])
        let none = payload(["hook_event_name": "Stop", "session_id": "s2"])
        guard case .ignored = HookHandler.handle(stdin: none, store: store, now: Self.now) else {
            Issue.record("no background_tasks was not ignored"); return
        }
        let unsafe = payload(["hook_event_name": "Stop", "session_id": "../x", "background_tasks": []])
        guard case .ignored = HookHandler.handle(stdin: unsafe, store: store, now: Self.now) else {
            Issue.record("unsafe session id was not ignored"); return
        }
        #expect(!FileManager.default.fileExists(atPath: store.appendingPathComponent("s2").path))
    }

    @Test("The background record never counts as a subagent")
    func recordIsNotASubagent() throws {
        let store = try Self.tempStore()
        defer { try? FileManager.default.removeItem(at: store.deletingLastPathComponent()) }
        let running = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "Stop", "session_id": "s1",
            "background_tasks": [["type": "shell", "status": "running", "description": "Tail", "command": "tail -f x"]],
        ])
        #expect(HookHandler.handle(stdin: running, store: store, now: Self.now) == .background(1))
        let session = Session(pid: 1, sessionId: "s1", cwd: "/w/x", status: "busy")
        let counts = SubagentCounter.counts(
            store: store, live: [session], startTimes: [:], installed: true, installedAt: nil, now: Self.now,
            stat: SubagentCounter.fileModificationTime)
        #expect(counts["s1"] == .count(0))
    }

    @Test("The badge shows subagents, background tasks after ▸, or both; the tooltip lists the tasks")
    func badgeAndTooltip() {
        func line(agents: Int?, background: [String]) -> SessionLine {
            var row = MenuLineTests.row(1, "busy", subagents: agents.map { .count($0) } ?? .count(0))
            row.background = background
            return MenuBuilder.line(row, message: nil)
        }
        #expect(MenuBuilder.badgeText(line(agents: 2, background: ["Dev server"])) == "2  ▸1")
        #expect(MenuBuilder.badgeText(line(agents: 0, background: ["Dev server", "Tail"])) == "▸2")
        #expect(MenuBuilder.badgeText(line(agents: 3, background: [])) == "3")
        #expect(MenuBuilder.badgeText(line(agents: 0, background: [])) == nil)
        #expect(line(agents: 0, background: ["Dev server", "Tail"]).tooltip.hasSuffix("\nBackground: Dev server; Tail"))
        #expect(!line(agents: 0, background: []).tooltip.contains("Background"))
    }

    @Test("SettingsHooks: allEvents adds Stop; install and uninstall act on the events given and validate them")
    func settingsEvents() throws {
        #expect(SettingsHooks.allEvents == ["SubagentStart", "SubagentStop", "SessionEnd", "Stop"])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bgset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = dir.appendingPathComponent("settings.json")
        try Data(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/bin/true"}]}]}}"#.utf8).write(to: settings)
        try SettingsHooks.install(settings: settings, command: "x/claude-monitor hook", monitorDir: dir.appendingPathComponent("m"),
                                  events: SettingsHooks.allEvents)
        let hooks = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])?["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == Set(SettingsHooks.allEvents))
        #expect((hooks["Stop"] as? [Any])?.count == 2)
        try SettingsHooks.uninstall(settings: settings, monitorDir: dir.appendingPathComponent("m"), events: SettingsHooks.allEvents)
        let after = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])?["hooks"] as? [String: Any])
        #expect(Set(after.keys) == ["Stop"])
        #expect((after["Stop"] as? [Any])?.count == 1)
        try Data(#"{"hooks":{"Stop":"oops"}}"#.utf8).write(to: settings)
        #expect(throws: SettingsHooksError.self) {
            try SettingsHooks.install(settings: settings, command: "x/claude-monitor hook", monitorDir: dir.appendingPathComponent("m"),
                                      events: SettingsHooks.allEvents)
        }
    }

    @Test("The CLI's install-hooks adds four groups and uninstall-hooks removes all four")
    func cliInstallsAndRemovesFour() throws {
        let binary = Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent("claude-monitor")
        try #require(FileManager.default.isExecutableFile(atPath: binary.path))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("bgcli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func run(_ command: String) throws -> Int32 {
            let process = Process()
            process.executableURL = binary
            process.arguments = [command]
            process.environment = ["HOME": home.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        let settings = home.appendingPathComponent(".claude/settings.json")
        #expect(try run("install-hooks") == 0)
        let hooks = try #require((try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])?["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == Set(SettingsHooks.allEvents))
        #expect(try run("uninstall-hooks") == 0)
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
        #expect(after?["hooks"] == nil)
    }
}
