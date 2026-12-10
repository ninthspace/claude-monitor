import Foundation
import MonitorCore

let arguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn") }
let command = arguments.first ?? "menu"

switch command {
case "hook":
    // Runs inside Claude Code's hooks: never prints, never fails, never touches AppKit.
    let input = FileHandle.standardInput.readDataToEndOfFile()
    if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty {
        let store = URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(".claude/monitor/subagents", isDirectory: true)
        _ = HookHandler.handle(stdin: input, store: store, now: Date())
    }
    exit(0)
case "debug-live":
    // Prints the pid of each live session in the given sessions directory, one per line.
    guard arguments.count >= 2 else {
        FileHandle.standardError.write(Data("usage: claude-monitor debug-live <sessions directory>\n".utf8))
        exit(64)
    }
    let decoded = SessionDecoder.decode(directory: URL(fileURLWithPath: arguments[1], isDirectory: true))
    let live = Liveness.live(decoded: decoded, processes: SystemProcessTable(), previous: [], timeZone: .current)
    for session in live.sorted(by: { $0.pid < $1.pid }) { print(session.pid) }
    exit(0)
case "debug-sweep":
    // Counts every session directory in a store as a live session; prints "<session id> <count>".
    guard arguments.count >= 2 else {
        FileHandle.standardError.write(Data("usage: claude-monitor debug-sweep <store>\n".utf8))
        exit(64)
    }
    let store = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let ids = ((try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? []).sorted()
    let sessions = ids.map { Session(pid: 0, sessionId: $0, cwd: "", status: "") }
    let counts = SubagentCounter.counts(
        store: store, live: sessions, startTimes: [:], installed: true, installedAt: nil, now: Date(),
        stat: SubagentCounter.fileModificationTime)
    for id in ids { print(id, counts[id]?.text ?? "–") }
    exit(0)
case "install-hooks", "uninstall-hooks":
    guard let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty else {
        FileHandle.standardError.write(Data("claude-monitor: HOME is not set\n".utf8))
        exit(1)
    }
    let homeURL = URL(fileURLWithPath: home, isDirectory: true)
    let settings = homeURL.appendingPathComponent(".claude/settings.json")
    let monitorDir = homeURL.appendingPathComponent(".claude/monitor", isDirectory: true)
    do {
        if command == "install-hooks" {
            let binary = homeURL.appendingPathComponent(".local/bin/claude-monitor").path
            let wrote = try SettingsHooks.install(
                settings: settings, command: SettingsHooks.hookCommand(binary: binary), monitorDir: monitorDir,
                events: SettingsHooks.allEvents)
            print(wrote ? "Added Claude Monitor's hooks to \(settings.path)" : "Claude Monitor's hooks are already in \(settings.path)")
        } else {
            let wrote = try SettingsHooks.uninstall(settings: settings, monitorDir: monitorDir, events: SettingsHooks.allEvents)
            print(wrote ? "Removed Claude Monitor's hooks from \(settings.path)" : "No Claude Monitor hooks in \(settings.path)")
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("claude-monitor: \(error)\n".utf8))
        exit(1)
    }
case "debug-menu":
    // Prints the menu the app would show for $HOME, one line per item.
    let home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.homeDirectoryForCurrentUser
    let snapshot = Monitor(home: home, processes: SystemProcessTable()).sweepNow()
    let tabs = arguments.contains("--titles") ? TabTitles.fetch(snapshot: snapshot, runner: OsascriptRunner()) : TabRead()
    print("Title: \(snapshot.title.text)\(snapshot.title.alert ? " (alert)" : "")")
    for line in MenuBuilder.lines(MenuBuilder.items(snapshot: snapshot, titles: tabs.titles, tabless: tabs.tabless)) { print(line) }
    exit(0)
case "debug-screenshot":
    // Draws the menu for made-up sessions to a PNG: debug-screenshot <path> [--dark].
    let options = arguments.dropFirst().filter { $0.hasPrefix("-") }
    let paths = arguments.dropFirst().filter { !$0.hasPrefix("-") }
    guard paths.count == 1, options.allSatisfy({ $0 == "--dark" }), let path = paths.first else {
        FileHandle.standardError.write(Data("usage: claude-monitor debug-screenshot <path.png> [--dark]\n".utf8))
        exit(1)
    }
    do { try Screenshot.write(to: URL(fileURLWithPath: path), dark: arguments.contains("--dark")) } catch {
        FileHandle.standardError.write(Data("claude-monitor: \(error)\n".utf8))
        exit(1)
    }
    exit(0)
case "focus":
    // Asks the running app to bring a session's terminal tab forward; the app holds the Automation permission.
    guard arguments.count == 2, Int32(arguments[1]) != nil else {
        FileHandle.standardError.write(Data("usage: claude-monitor focus <pid>\n".utf8))
        exit(64)
    }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "claude-monitor://focus/\(arguments[1])"]
    do { try open.run(); open.waitUntilExit() } catch { exit(1) }
    exit(open.terminationStatus)
case "sessions":
    // Prints ~/.claude/monitor/sessions.json, which the app writes, with appRunning added.
    let home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.homeDirectoryForCurrentUser
    let stateFile = home.appendingPathComponent(".claude/monitor/sessions.json")
    let result = SessionsCommand.render(stateFile: stateFile) { AppCheck.isApp(pid: $0, ownPid: getpid()) }
    print(result.output)
    exit(result.status)
case "update":
    // update [--check]: compares with the checkout's remote, and without --check installs a newer version.
    let options = arguments.dropFirst()
    guard options.allSatisfy({ $0 == "--check" }) else {
        FileHandle.standardError.write(Data("usage: claude-monitor update [--check]\n".utf8))
        exit(64)
    }
    guard let installed = InstalledBuild.running else {
        FileHandle.standardError.write(Data(
            "claude-monitor: this copy was not installed by install.sh from a git checkout, so it cannot update itself\n".utf8))
        exit(1)
    }
    switch Updates.check(installed: installed, git: SystemGit(), fetch: true) {
    case .failed(let reason):
        FileHandle.standardError.write(Data("claude-monitor: update check failed: \(reason)\n".utf8))
        exit(1)
    case .upToDate(let version):
        print("Claude Monitor \(version) is up to date.")
        exit(0)
    case .available(let version, let latest, let target):
        print("Update available: \(version) → \(latest)")
        if options.contains("--check") { exit(0) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [installed.checkout.appendingPathComponent("scripts/update.sh").path, target]
        do { try process.run() } catch {
            FileHandle.standardError.write(Data("claude-monitor: \(error)\n".utf8))
            exit(1)
        }
        process.waitUntilExit()
        exit(process.terminationStatus)
    }
case "menu":
    runMenuBar()
default:
    FileHandle.standardError.write(Data("claude-monitor: unknown command \(command)\n".utf8))
    exit(64)
}
