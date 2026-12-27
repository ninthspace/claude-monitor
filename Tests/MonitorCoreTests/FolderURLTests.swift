import Foundation
import Testing

@testable import MonitorCore

@Suite("Folder links")
struct FolderURLTests {
    static let ghostty = TerminalApp(bundlePath: "/Applications/Ghostty.app", name: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty")
    static let iTerm = TerminalApp(bundlePath: "/Applications/iTerm.app", name: "iTerm2", bundleIdentifier: "com.googlecode.iterm2")
    static let editor = TerminalApp(bundlePath: "/Applications/Code.app", name: "Code", bundleIdentifier: "com.microsoft.VSCode")

    let home: URL
    init() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("folder-url-\(UUID().uuidString)")
        for name in ["app/docs", "app-two", "My Project", "Thing.app"] {
            try FileManager.default.createDirectory(at: made.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: made.appendingPathComponent("file.sh"))
        home = URL(fileURLWithPath: try #require(FolderURL.canonical(made.path)))
    }

    func session(_ pid: Int32, _ folder: String, at seconds: Double = 0) -> Session {
        Session(pid: pid, sessionId: "s\(pid)", cwd: home.path + "/" + folder, status: "idle", statusUpdatedAt: Date(timeIntervalSince1970: seconds))
    }

    func action(_ link: String, _ sessions: [(Session, TerminalApp?)] = [], installed: [TerminalApp] = [ghostty]) throws -> FolderURL.Action {
        var snapshot = Snapshot.empty
        snapshot.sessions = sessions.map(\.0)
        for (session, app) in sessions { snapshot.terminals[session.pid] = app }
        return FolderURL.action(try #require(URL(string: link)), snapshot: snapshot, home: home, installed: installed)
    }

    @Test func opensAWindowWhereNoSessionRuns() throws {
        #expect(try action("claude-monitor://open?path=~/app") == .open(path: home.path + "/app", app: Self.ghostty))
        #expect(try action("claude-monitor://open?path=~/My%20Project") == .open(path: home.path + "/My Project", app: Self.ghostty))
        #expect(FolderURL.openArguments(path: "/a b", app: Self.ghostty) == ["-a", "/Applications/Ghostty.app", "/a b"])
    }

    @Test func focusesASessionInTheFolderBeforeOneInsideIt() throws {
        let inside = session(1, "app/docs", at: 90), old = session(2, "app", at: 10), new = session(3, "app", at: 20)
        #expect(try action("claude-monitor://open?path=~/app", [(inside, Self.ghostty), (old, Self.ghostty), (new, Self.ghostty)]) == .focus(new))
        #expect(try action("claude-monitor://open?path=~/app", [(inside, Self.ghostty)]) == .focus(inside))
    }

    @Test func aNeighbourOrASessionWithNoTerminalIsNotFocused() throws {
        #expect(try action("claude-monitor://open?path=~/app", [(session(1, "app-two"), Self.iTerm), (session(2, "app"), nil)])
            == .open(path: home.path + "/app", app: Self.iTerm))
    }

    @Test func usesTheTerminalMostSessionsRunIn() throws {
        let running = [(session(1, "app-two"), Self.iTerm), (session(2, "app-two"), Self.iTerm), (session(3, "app-two"), Self.ghostty)]
        #expect(try action("claude-monitor://open?path=~/app", running) == .open(path: home.path + "/app", app: Self.iTerm))
        #expect(try action("claude-monitor://open?path=~/app", [(session(1, "app-two"), Self.editor)]) == .open(path: home.path + "/app", app: Self.ghostty))
    }

    @Test(arguments: ["~/missing", "~/file.sh", "~/Thing.app", "app", "", "~other/app"])
    func ignoresWhatIsNotAFolder(path: String) throws {
        guard case .ignore = try action("claude-monitor://open?path=\(path)") else { Issue.record("\(path) was opened"); return }
    }

    @Test func ignoresOtherLinksAndNoTerminal() throws {
        for link in ["claude-monitor://open", "claude-monitor://focus/1", "other://open?path=~/app"] {
            guard case .ignore = try action(link) else { Issue.record("\(link) was opened"); return }
        }
        guard case .ignore = try action("claude-monitor://open?path=~/app", installed: []) else { Issue.record("opened with no terminal"); return }
    }
}
