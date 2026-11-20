import Foundation
import Testing

@testable import MonitorCore

final class FakeRunner: ScriptRunner, @unchecked Sendable {
    var result: (exitStatus: Int32, stdout: String, stderr: String)
    var scripts: [String] = []
    init(_ result: (Int32, String, String)) { self.result = result }
    func run(_ script: String) -> (exitStatus: Int32, stdout: String, stderr: String) {
        scripts.append(script)
        return result
    }
}

final class FakeActivator: AppActivator, @unchecked Sendable {
    var activated: [TerminalApp] = []
    func activate(_ app: TerminalApp) { activated.append(app) }
}

@Suite("Terminal focus scripts, outcomes and click handling")
struct FocusTests {
    static let ghostty = TerminalApp(bundlePath: "/Applications/Ghostty.app", name: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty")
    static let iTerm = TerminalApp(bundlePath: "/Applications/iTerm.app", name: "iTerm2", bundleIdentifier: "com.googlecode.iterm2")
    static let terminal = TerminalApp(bundlePath: "/System/Applications/Utilities/Terminal.app", name: "Terminal", bundleIdentifier: "com.apple.Terminal")
    static let code = TerminalApp(bundlePath: "/Applications/Code.app", name: "Code", bundleIdentifier: "com.microsoft.VSCode")

    struct Recorded: Decodable { var exitStatus: Int32; var stdout: String; var stderr: String }

    static func recordedNoMatch() throws -> Recorded {
        let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
            .appendingPathComponent("focus/ghostty-no-match.json")
        return try JSONDecoder().decode(Recorded.self, from: Data(contentsOf: url))
    }

    @Test("Ghostty, iTerm and Terminal get a script with the quoted tty, activate and the no-match text; other apps none")
    func scripts() throws {
        for app in [Self.ghostty, Self.iTerm, Self.terminal] {
            let script = try #require(FocusScript.script(app: app, tty: "/dev/ttys041"), "\(app.name)")
            #expect(script.contains("\"/dev/ttys041\""), "\(app.name)")
            #expect(script.contains("activate"), "\(app.name)")
            #expect(script.contains("\"no match\""), "\(app.name)")
        }
        #expect(FocusScript.script(app: Self.code, tty: "/dev/ttys041") == nil)
        let ghostty = try #require(FocusScript.script(app: Self.ghostty, tty: "/dev/ttys041"))
        let order = ["repeat with w in windows", "repeat with tb in tabs of w", "repeat with term in terminals of tb",
                     "set wid to id of w", "set tid to id of tb", "set mid to id of term",
                     "select tab (tab id tid of window id wid)", "activate window (window id wid)", "focus (terminal id mid)"]
        let positions = order.compactMap { ghostty.range(of: $0)?.lowerBound }
        #expect(positions.count == order.count, "Ghostty script lacks a tab-selection step:\n\(ghostty)")
        #expect(positions == positions.sorted())
        // The app itself is activated right after the terminal is focused.
        let lines = ghostty.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let focusLine = try #require(lines.firstIndex(of: "focus (terminal id mid)"))
        #expect(lines[focusLine + 1] == "activate", "no app-level activate after focus term:\n\(ghostty)")
        // Control: no step after the match acts on a loop reference, however it is spelled.
        #expect(Self.actsOnLoopReference(ghostty, after: "set wid to id of w", variables: ["w", "tb", "term"]) == nil)
    }

    /// The first line after `marker` whose command (select, activate, focus, tell) names one of `variables`.
    static func actsOnLoopReference(_ script: String, after marker: String, variables: [String]) -> String? {
        guard let start = script.range(of: marker) else { return "missing \(marker)" }
        let commands = ["select", "activate", "focus", "tell"]
        for line in script[start.upperBound...].split(separator: "\n") {
            let words = line.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            guard let first = words.first, commands.contains(first) else { continue }
            if words.dropFirst().contains(where: variables.contains) { return String(line) }
        }
        return nil
    }

    @Test("iTerm reads the window and session ids and selects inside window id; Terminal sets the tab before the window index")
    func windowOrderChangesLast() throws {
        let iTerm = try #require(FocusScript.script(app: Self.iTerm, tty: "/dev/ttys041"))
        let i = ["set wid to id of w", "set sid to id of s", "tell window id wid", "if id of s2 is sid then",
                 "tell s2 to select", "tell t2 to select"].compactMap { iTerm.range(of: $0)?.lowerBound }
        #expect(i.count == 6 && i == i.sorted(), "iTerm order:\n\(iTerm)")
        #expect(Self.actsOnLoopReference(iTerm, after: "set wid to id of w", variables: ["w", "t", "s"]) == nil, "iTerm:\n\(iTerm)")
        let terminal = try #require(FocusScript.script(app: Self.terminal, tty: "/dev/ttys041"))
        let t = ["set selected tab of w to t", "set index of w to 1"].compactMap { terminal.range(of: $0)?.lowerBound }
        #expect(t.count == 2 && t == t.sorted(), "Terminal order:\n\(terminal)")
        #expect(FocusScript.script(app: Self.ghostty, tty: "/dev/x\"y")?.contains("\"/dev/x\\\"y\"") == true)
    }

    @Test("The recorded no-match result, -1743, -1708, scripting disabled, success and other failures map to their outcomes")
    func outcomes() throws {
        let recorded = try Self.recordedNoMatch()
        #expect(FocusScript.outcome(exitStatus: recorded.exitStatus, stdout: recorded.stdout, stderr: recorded.stderr) == .noMatch)
        #expect(FocusScript.outcome(exitStatus: 1, stdout: "", stderr: "execution error: Not authorized to send Apple events to Terminal. (-1743)") == .permissionDenied)
        #expect(FocusScript.outcome(exitStatus: 1, stdout: "", stderr: "execution error: Ghostty got an error: AppleEvent handler failed. (-1708)") == .scriptingDisabled)
        #expect(FocusScript.outcome(exitStatus: 1, stdout: "", stderr: "Scripting is disabled for this app") == .scriptingDisabled)
        #expect(FocusScript.outcome(exitStatus: 0, stdout: "", stderr: "") == .focused)
        #expect(FocusScript.outcome(exitStatus: 0, stdout: "\n", stderr: "") == .focused)
        let other = "34:38: execution error: Ghostty got an error: Can’t get terminal 99999. Invalid index. (-1719)"
        #expect(FocusScript.outcome(exitStatus: 1, stdout: "", stderr: other) == .failed(other))
    }

    @Test("A denied row shows the Automation message until a later click on it focuses")
    func permissionMessage() {
        let runner = FakeRunner((1, "", "execution error: Not authorized to send Apple events to Ghostty. (-1743)"))
        let controller = FocusController(runner: runner, activator: FakeActivator())
        #expect(controller.focus(pid: 7, app: Self.ghostty, tty: "/dev/ttys001") == .permissionDenied)
        #expect(controller.messages[7] == "Allow Claude Monitor to control Ghostty in System Settings › Privacy & Security › Automation")
        runner.result = (0, "", "")
        #expect(controller.focus(pid: 7, app: Self.ghostty, tty: "/dev/ttys001") == .focused)
        #expect(controller.messages[7] == nil)
    }

    @Test("Messages of sessions that ended are dropped, so a reused pid starts without one")
    func messagesPrunedForEndedSessions() {
        let runner = FakeRunner((1, "", "Not authorized to send Apple events to Ghostty. (-1743)"))
        let controller = FocusController(runner: runner, activator: FakeActivator())
        controller.focus(pid: 7, app: Self.ghostty, tty: "/dev/ttys001")
        controller.focus(pid: 8, app: Self.ghostty, tty: "/dev/ttys002")
        controller.keepMessages(for: [8])
        #expect(controller.messages[7] == nil)
        #expect(controller.messages[8] != nil)
    }

    @Test("A script writing more than a pipe buffer to stderr does not block the runner")
    func largeStderrDoesNotBlock() {
        // An AppleScript error whose message is 262,144 characters: osascript writes it to stderr.
        let script = "set s to \"x\"\nrepeat 18 times\nset s to s & s\nend repeat\nerror s"
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: (exitStatus: Int32, stdout: String, stderr: String) = (0, "", "")
        DispatchQueue.global().async {
            result = OsascriptRunner().run(script)
            done.signal()
        }
        let finished = done.wait(timeout: .now() + 20) == .success
        #expect(finished, "the runner did not return within 20 s")
        guard finished else { return }
        #expect(result.exitStatus != 0)
        #expect(result.stderr.count >= 200_000)
    }

    @Test("Fallback activation for no match, scripting disabled and failure; none for focused or denied; nothing without an app")
    func fallbackActivation() {
        let cases: [((Int32, String, String), Bool)] = [
            ((0, "no match\n", ""), true),
            ((1, "", "AppleEvent handler failed. (-1708)"), true),
            ((1, "", "Invalid index. (-1719)"), true),
            ((0, "", ""), false),
            ((1, "", "Not authorized to send Apple events to Ghostty. (-1743)"), false),
        ]
        for (result, activates) in cases {
            let activator = FakeActivator()
            FocusController(runner: FakeRunner(result), activator: activator).focus(pid: 1, app: Self.ghostty, tty: "/dev/ttys001")
            #expect(activator.activated == (activates ? [Self.ghostty] : []), "\(result)")
        }
        let runner = FakeRunner((0, "", ""))
        let activator = FakeActivator()
        #expect(FocusController(runner: runner, activator: activator).focus(pid: 1, app: nil, tty: "/dev/ttys001") == nil)
        #expect(runner.scripts.isEmpty)
        #expect(activator.activated.isEmpty)
        let noTty = FakeActivator()
        FocusController(runner: runner, activator: noTty).focus(pid: 1, app: Self.ghostty, tty: nil)
        #expect(noTty.activated == [Self.ghostty])
        #expect(runner.scripts.isEmpty)
    }
}
