import Darwin
import Foundation
import Testing

@testable import MonitorCore

/// Spawns `/bin/sleep 60` (optionally on a fresh pty as its controlling tty) and kills it on `stop()`.
final class SleepChild {
    let pid: pid_t
    let ptyName: String?
    private var master: Int32 = -1
    private var slave: Int32 = -1

    init(onPty: Bool = false) throws {
        var name = [CChar](repeating: 0, count: 128)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var arguments: [String]
        if onPty {
            try #require(openpty(&master, &slave, &name, nil, nil) == 0)
            ptyName = String(cString: name)
            // After setsid, the first tty the child opens becomes its controlling tty.
            arguments = ["/bin/sh", "-c", "exec /bin/sleep 60 <\(String(cString: name))"]
        } else {
            ptyName = nil
            arguments = ["/bin/sleep", "60"]
        }
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var spawned: pid_t = 0
        try #require(posix_spawn(&spawned, arguments[0], &actions, &attributes, argv, environ) == 0)
        pid = spawned
        if onPty { usleep(300_000) }
    }

    private var stopped = false

    /// Kills and reaps the child once; later calls do nothing, so a reused pid is never signalled.
    func stop() {
        guard !stopped else { return }
        stopped = true
        kill(pid, SIGKILL)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        if master >= 0 { close(master) }
        if slave >= 0 { close(slave) }
    }
}

enum MonitorFixture {
    static func home() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }

    /// A session file for a live process, its `procStart` in the C locale's `%c` form for its real start.
    static func writeSession(pid: Int32, sessionId: String, status: String, in directory: URL) throws {
        let start = try #require(SystemProcessTable().process(pid)).startTime
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        let object: [String: Any] = [
            "pid": Int(pid), "sessionId": sessionId, "cwd": "/Users/user/Work/git/project-m", "status": status,
            "procStart": formatter.string(from: start), "startedAt": Int(start.timeIntervalSince1970 * 1000) + 1000,
            "statusUpdatedAt": Int(Date().timeIntervalSince1970 * 1000), "kind": "interactive",
        ]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: directory.appendingPathComponent("\(pid).json"), options: .atomic)
    }

    static func installHooks(home: URL) throws {
        try SettingsHooks.install(
            settings: home.appendingPathComponent(".claude/settings.json"),
            command: SettingsHooks.hookCommand(binary: "/x/claude-monitor"),
            monitorDir: home.appendingPathComponent(".claude/monitor"))
    }

    /// Polls `monitor.snapshot` until `condition` holds or `deadline` seconds pass.
    static func waitFor(_ monitor: Monitor, within deadline: TimeInterval = 1.5, _ condition: (Snapshot) -> Bool) -> Bool {
        let end = Date().addingTimeInterval(deadline)
        while Date() < end {
            if condition(monitor.snapshot) { return true }
            usleep(20_000)
        }
        return condition(monitor.snapshot)
    }
}

@Suite("Monitor reflects changes within the sweep interval plus 1 s", .serialized)
struct MonitorIntegrationTests {
    typealias F = MonitorFixture

    @Test("A status change, a store entry, a process exit, directories created late and deleted and recreated all show within 1.5 s")
    func changesShowWithinDeadline() throws {
        let home = try F.home()
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = home.appendingPathComponent(".claude/sessions")
        let store = home.appendingPathComponent(".claude/monitor/subagents")
        // Hooks first: a process started before `hooks-installed-at` (whole seconds) shows `–`.
        try F.installHooks(home: home)
        usleep(1_100_000)
        let child = try SleepChild()
        defer { child.stop() }
        let monitor = Monitor(home: home, processes: SystemProcessTable(), interval: 0.5)
        monitor.start()
        defer { monitor.stop() }

        // The sessions directory created after start.
        try F.writeSession(pid: child.pid, sessionId: "s-m1", status: "idle", in: sessions)
        #expect(F.waitFor(monitor) { $0.rows.first?.pid == child.pid }, "session file in a new sessions directory")

        // A status change.
        try F.writeSession(pid: child.pid, sessionId: "s-m1", status: "waiting", in: sessions)
        #expect(F.waitFor(monitor) { $0.rows.first?.state == "waiting" && $0.title.count == 1 }, "status change")

        // The store created after start, and an entry added.
        try FileManager.default.createDirectory(at: store.appendingPathComponent("s-m1"), withIntermediateDirectories: true)
        try Data().write(to: store.appendingPathComponent("s-m1/agent1"))
        #expect(F.waitFor(monitor) { $0.rows.first?.subagents == "1" }, "store created, entry added")
        try Data().write(to: store.appendingPathComponent("s-m1/agent2"))
        #expect(F.waitFor(monitor) { $0.rows.first?.subagents == "2" }, "store entry added")

        // The store deleted and recreated.
        try FileManager.default.removeItem(at: store)
        #expect(F.waitFor(monitor) { $0.rows.first?.subagents == "0" }, "store deleted")
        try FileManager.default.createDirectory(at: store.appendingPathComponent("s-m1"), withIntermediateDirectories: true)
        try Data().write(to: store.appendingPathComponent("s-m1/agent3"))
        #expect(F.waitFor(monitor) { $0.rows.first?.subagents == "1" }, "store recreated")

        // The sessions directory deleted and recreated.
        try FileManager.default.removeItem(at: sessions)
        #expect(F.waitFor(monitor) { $0.rows.isEmpty }, "sessions directory deleted")
        try F.writeSession(pid: child.pid, sessionId: "s-m1", status: "busy", in: sessions)
        #expect(F.waitFor(monitor) { $0.rows.first?.state == "busy" }, "sessions directory recreated")

        // The process exiting.
        child.stop()
        #expect(F.waitFor(monitor) { $0.rows.isEmpty }, "process exit")
    }

    @Test("With a 60 s timer, file-system events alone bring a new session file, a status change and a store entry into the snapshot within 1.5 s")
    func fileSystemEventsTriggerSweeps() throws {
        let home = try F.home()
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = home.appendingPathComponent(".claude/sessions")
        let store = home.appendingPathComponent(".claude/monitor/subagents")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try F.installHooks(home: home)
        usleep(1_100_000)
        let child = try SleepChild()
        defer { child.stop() }
        let monitor = Monitor(home: home, processes: SystemProcessTable(), interval: 60)
        var sweeps = 0
        let lock = NSLock()
        monitor.onSnapshot = { _ in lock.lock(); sweeps += 1; lock.unlock() }
        monitor.start()
        defer { monitor.stop() }
        // The first sweep, from the timer, sets up the stream.
        #expect(F.waitFor(monitor) { _ in lock.lock(); defer { lock.unlock() }; return sweeps >= 1 })
        usleep(300_000)
        try F.writeSession(pid: child.pid, sessionId: "s-fs", status: "idle", in: sessions)
        #expect(F.waitFor(monitor) { $0.rows.first?.pid == child.pid }, "new session file")
        try F.writeSession(pid: child.pid, sessionId: "s-fs", status: "waiting", in: sessions)
        #expect(F.waitFor(monitor) { $0.rows.first?.state == "waiting" }, "status change")
        try FileManager.default.createDirectory(at: store.appendingPathComponent("s-fs"), withIntermediateDirectories: true)
        try Data().write(to: store.appendingPathComponent("s-fs/agent1"))
        #expect(F.waitFor(monitor) { $0.rows.first?.subagents == "1" }, "store entry")
    }

    @Test("Installing the hooks while the monitor runs clears the hooks-not-installed flag within 1.5 s")
    func installingHooksClearsFlag() throws {
        let home = try F.home()
        defer { try? FileManager.default.removeItem(at: home) }
        let monitor = Monitor(home: home, processes: SystemProcessTable(), interval: 0.5)
        monitor.start()
        defer { monitor.stop() }
        #expect(F.waitFor(monitor) { !$0.hooksInstalled })
        try F.installHooks(home: home)
        #expect(F.waitFor(monitor) { $0.hooksInstalled })
    }

    @Test("TerminalLocator returns the pty of a child started on one, and nil for a child with no controlling tty")
    func locatorReadsTty() throws {
        let onPty = try SleepChild(onPty: true)
        defer { onPty.stop() }
        let noTty = try SleepChild()
        defer { noTty.stop() }
        #expect(TerminalLocator.locate(pid: onPty.pid, processes: SystemProcessTable()).tty == onPty.ptyName)
        #expect(TerminalLocator.locate(pid: noTty.pid, processes: SystemProcessTable()).tty == nil)
    }
}

struct InjectedTable: ProcessTable {
    var entries: [Int32: ProcessInfoEntry]
    func process(_ pid: Int32) -> ProcessInfoEntry? { entries[pid] }
}

@Suite("Terminal locator, menu builder and wake observer")
struct MenuUnitTests {
    static func entry(_ path: String, parent: Int32, comm: String = "x") -> ProcessInfoEntry {
        ProcessInfoEntry(startTime: Date(), comm: comm, ttyDevice: nil, parentPid: parent, executablePath: path)
    }

    @Test("The most distant .app ancestor, as its outermost bundle; nil when no ancestor is in an app")
    func locatorChains() {
        let code = InjectedTable(entries: [
            100: Self.entry("/Users/u/.local/share/claude/versions/2.1.329", parent: 90, comm: "claude"),
            90: Self.entry("/bin/zsh", parent: 80),
            80: Self.entry("/Applications/Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", parent: 70),
            70: Self.entry("/Applications/Code.app/Contents/MacOS/Electron", parent: 1),
        ])
        #expect(TerminalLocator.locate(pid: 100, processes: code).app?.bundlePath == "/Applications/Code.app")
        let ghostty = InjectedTable(entries: [
            10473: Self.entry("/Users/u/.local/share/claude/versions/2.1.328", parent: 9791, comm: "claude"),
            9791: Self.entry("/bin/zsh", parent: 9790),
            9790: Self.entry("/usr/bin/login", parent: 30229),
            30229: Self.entry("/Applications/Ghostty.app/Contents/MacOS/ghostty", parent: 1),
        ])
        let found = TerminalLocator.locate(pid: 10473, processes: ghostty).app
        #expect(found?.bundlePath == "/Applications/Ghostty.app")
        #expect(found?.name == "Ghostty")
        let tmux = InjectedTable(entries: [
            200: Self.entry("/Users/u/.local/share/claude/versions/2.1.329", parent: 190, comm: "claude"),
            190: Self.entry("/bin/zsh", parent: 180),
            180: Self.entry("/opt/homebrew/bin/tmux", parent: 1),
        ])
        #expect(TerminalLocator.locate(pid: 200, processes: tmux).app == nil)
        let nested = InjectedTable(entries: [
            300: Self.entry("/Users/u/.local/share/claude/versions/2.1.329", parent: 290, comm: "claude"),
            290: Self.entry("/Applications/Inner.app/Contents/MacOS/inner", parent: 280),
            280: Self.entry("/Applications/Outer.app/Contents/MacOS/outer", parent: 1),
        ])
        #expect(TerminalLocator.locate(pid: 300, processes: nested).app?.bundlePath == "/Applications/Outer.app")
    }

    static func row(_ pid: Int32, _ directory: String) -> Row {
        Row(pid: pid, sessionId: "s\(pid)", directory: directory, name: nil, state: "idle", subagents: "0",
            terminal: "Ghostty", tooltip: "/w/\(directory)", status: "idle")
    }

    @Test("Rows in snapshot order with text and tooltip, the notices only when they apply, and Quit last")
    func menuItems() {
        var snapshot = Snapshot.empty
        snapshot.rows = [Self.row(2, "b"), Self.row(1, "a")]
        snapshot.hooksInstalled = true
        let items = MenuBuilder.items(snapshot: snapshot)
        #expect(items.count == 4)
        guard case .session(let first) = items[0] else { Issue.record("first item"); return }
        #expect(first.row.pid == 1)
        #expect(MenuBuilder.text(first) == "○  a")
        #expect(first.tooltip == "/w/a\nGhostty")
        guard case .session(let second) = items[1] else { Issue.record("second item"); return }
        #expect(second.row.pid == 2)
        #expect(items[2] == .separator)
        #expect(items.last == .quit)
        #expect(!items.contains(.info(MenuBuilder.hooksNotInstalled)))
        #expect(!items.contains(.info(MenuBuilder.noSessions)))

        snapshot.hooksInstalled = false
        #expect(MenuBuilder.items(snapshot: snapshot).contains(.info(MenuBuilder.hooksNotInstalled)))
        snapshot.rows = []
        let empty = MenuBuilder.items(snapshot: snapshot)
        #expect(empty.contains(.info(MenuBuilder.noSessions)))
        #expect(empty.last == .quit)
    }

    @Test("The wake observer calls its action when the wake notification is posted on the injected centre")
    func wakeObserver() {
        let center = NotificationCenter()
        var calls = 0
        let observer = WakeObserver(center: center) { calls += 1 }
        center.post(name: Notification.Name("NSWorkspaceDidWakeNotification"), object: nil)
        #expect(calls == 1)
        center.post(name: Notification.Name("SomethingElse"), object: nil)
        #expect(calls == 1)
        _ = observer
    }
}
