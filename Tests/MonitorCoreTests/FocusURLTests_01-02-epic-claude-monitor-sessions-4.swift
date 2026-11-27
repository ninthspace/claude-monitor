import Foundation
import Testing

@testable import MonitorCore

/// Acceptance tests for 01-02-epic-claude-monitor-sessions Story 4: focus a session by URL.
///
/// API these tests fix, in MonitorCore (minimal):
///
///     public enum FocusURL {
///         public static func handle(
///             _ url: URL, snapshot: Snapshot?,
///             focus: (Session, TerminalApp?, String?) -> Void, log: (String) -> Void)
///
///         /// Holds URLs received while there is no snapshot yet.
///         public struct Queue {
///             public init()
///             /// With a snapshot, handles `url` as `handle` does; with nil, holds it.
///             public mutating func receive(
///                 _ url: URL, snapshot: Snapshot?,
///                 focus: (Session, TerminalApp?, String?) -> Void, log: (String) -> Void)
///             /// Handles every held URL against `snapshot`.
///             public mutating func snapshotArrived(
///                 _ snapshot: Snapshot,
///                 focus: (Session, TerminalApp?, String?) -> Void, log: (String) -> Void)
///         }
///     }
///
/// The closures may be escaping or not; the tests only call through them synchronously.
@Suite("FocusURL handling (01-02-epic-claude-monitor-sessions-4)")
struct FocusURLTests_01_02_epic_claude_monitor_sessions_4 {
    // MARK: - Fixture helpers

    static let ghostty = TerminalApp(
        bundlePath: "/Applications/Ghostty.app", name: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty")
    static let terminalApp = TerminalApp(
        bundlePath: "/System/Applications/Utilities/Terminal.app", name: "Terminal",
        bundleIdentifier: "com.apple.Terminal")
    static let iTerm = TerminalApp(
        bundlePath: "/Applications/iTerm.app", name: "iTerm2", bundleIdentifier: "com.googlecode.iterm2")

    static func session(_ pid: Int32, cwd: String) -> Session {
        Session(
            pid: pid, sessionId: "00000000-0000-4000-8000-\(String(format: "%012d", pid))", cwd: cwd,
            status: "idle")
    }

    /// Three live sessions, each with its own terminal and tty, so passing the wrong session's
    /// terminal or tty, or the first session regardless, is detectable.
    static let first = session(1101, cwd: "/Users/dev/Work/git/alpha")
    static let second = session(2202, cwd: "/Users/dev/Work/git/beta")
    static let third = session(3303, cwd: "/Users/dev/Work/git/gamma")

    static let terminals: [Int32: TerminalApp] = [1101: terminalApp, 2202: ghostty, 3303: iTerm]
    static let ttys: [Int32: String] = [1101: "/dev/ttys001", 2202: "/dev/ttys022", 3303: "/dev/ttys033"]

    /// A snapshot as `Monitor` builds it: sessions, their terminals, ttys and rows.
    static func snapshot() -> Snapshot {
        let sessions = [first, second, third]
        var snapshot = Snapshot.empty
        snapshot.sessions = sessions
        snapshot.terminals = terminals
        snapshot.ttys = ttys
        snapshot.rows = RowModel.rows(sessions, counts: [:], terminals: terminals.mapValues(\.name))
        return snapshot
    }

    static func url(_ string: String) throws -> URL {
        try #require(URL(string: string))
    }

    /// Records every call through the `focus` and `log` seams.
    final class Recorder {
        var focused: [(session: Session, app: TerminalApp?, tty: String?)] = []
        var logged: [String] = []

        func focus(_ session: Session, _ app: TerminalApp?, _ tty: String?) {
            focused.append((session, app, tty))
        }

        func log(_ message: String) { logged.append(message) }
    }

    static func handle(_ url: URL, snapshot: Snapshot?) -> Recorder {
        let recorder = Recorder()
        FocusURL.handle(
            url, snapshot: snapshot,
            focus: { recorder.focus($0, $1, $2) },
            log: { recorder.log($0) })
        return recorder
    }

    // MARK: - Live pid

    @Test(
        "focus is called with the live session, its terminal app and its tty",
        arguments: [first.pid, second.pid, third.pid])
    func liveSessionIsFocused(pid: Int32) throws {
        let recorder = Self.handle(try Self.url("claude-monitor://focus/\(pid)"), snapshot: Self.snapshot())

        #expect(recorder.focused.count == 1)
        let call = try #require(recorder.focused.first)
        #expect(call.session.pid == pid)
        #expect(call.session == Self.snapshot().sessions.first { $0.pid == pid })
        #expect(call.app == Self.terminals[pid])
        #expect(call.tty == Self.ttys[pid])
    }

    @Test("a live session that is not the first is focused, not the first session")
    func nonFirstLiveSessionIsFocused() throws {
        let recorder = Self.handle(
            try Self.url("claude-monitor://focus/\(Self.third.pid)"), snapshot: Self.snapshot())

        let call = try #require(recorder.focused.first)
        #expect(call.session == Self.third)
        #expect(call.session != Self.first)
        #expect(call.app == Self.iTerm)
        #expect(call.tty == "/dev/ttys033")
    }

    // MARK: - Rejected URLs

    /// Each is rejected against a snapshot holding live sessions, so a handler that focuses the
    /// first session regardless (the control) fails, as does one that ignores the host.
    static let rejected: [String] = [
        "claude-monitor://focus/9999",  // unknown pid
        "claude-monitor://focus/4242",  // unknown pid
        "claude-monitor://focus/abc",  // non-numeric pid
        "claude-monitor://focus/22o2",  // non-numeric pid
        "claude-monitor://other/2202",  // another host, live pid
        "claude-monitor://switch/1101",  // another host, live pid
    ]

    @Test("a rejected URL does not call focus and calls log with a reason", arguments: rejected)
    func rejectedURLIsLoggedNotFocused(_ string: String) throws {
        let recorder = Self.handle(try Self.url(string), snapshot: Self.snapshot())

        #expect(recorder.focused.isEmpty)
        #expect(!recorder.logged.isEmpty)
        #expect(recorder.logged.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    @Test("an unknown pid does not focus the first session (control)")
    func unknownPidDoesNotFocusFirstSession() throws {
        let recorder = Self.handle(try Self.url("claude-monitor://focus/9999"), snapshot: Self.snapshot())

        #expect(!recorder.focused.contains { $0.session == Self.first })
        #expect(recorder.focused.isEmpty)
    }

    // MARK: - Before the first snapshot

    @Test("a URL received before the first snapshot is held, then handled when the first snapshot arrives")
    func urlBeforeFirstSnapshotIsHeldThenHandled() throws {
        let recorder = Recorder()
        var queue = FocusURL.Queue()

        queue.receive(
            try Self.url("claude-monitor://focus/\(Self.second.pid)"), snapshot: nil,
            focus: { recorder.focus($0, $1, $2) }, log: { recorder.log($0) })
        #expect(recorder.focused.isEmpty)

        queue.snapshotArrived(
            Self.snapshot(), focus: { recorder.focus($0, $1, $2) }, log: { recorder.log($0) })

        #expect(recorder.focused.count == 1)
        let call = try #require(recorder.focused.first)
        #expect(call.session == Self.second)
        #expect(call.app == Self.ghostty)
        #expect(call.tty == "/dev/ttys022")
    }

    @Test("every URL received before the first snapshot is handled when it arrives")
    func everyHeldURLIsHandled() throws {
        let recorder = Recorder()
        var queue = FocusURL.Queue()

        for pid in [Self.second.pid, Self.third.pid] {
            queue.receive(
                try Self.url("claude-monitor://focus/\(pid)"), snapshot: nil,
                focus: { recorder.focus($0, $1, $2) }, log: { recorder.log($0) })
        }
        #expect(recorder.focused.isEmpty)

        queue.snapshotArrived(
            Self.snapshot(), focus: { recorder.focus($0, $1, $2) }, log: { recorder.log($0) })

        #expect(Set(recorder.focused.map(\.session.pid)) == [Self.second.pid, Self.third.pid])
        #expect(recorder.focused.count == 2)
    }

    @Test("a held URL for an unknown pid is logged, not focused, when the first snapshot arrives")
    func heldUnknownPidIsLoggedOnArrival() throws {
        let recorder = Recorder()
        var queue = FocusURL.Queue()

        queue.receive(
            try Self.url("claude-monitor://focus/9999"), snapshot: nil,
            focus: { recorder.focus($0, $1, $2) }, log: { recorder.log($0) })
        let loggedBefore = recorder.logged.count

        queue.snapshotArrived(
            Self.snapshot(), focus: { recorder.focus($0, $1, $2) }, log: { recorder.log($0) })

        #expect(recorder.focused.isEmpty)
        #expect(recorder.logged.count > loggedBefore)
    }

    @Test("a URL received once a snapshot exists is handled at once")
    func urlWithSnapshotIsHandledAtOnce() throws {
        let recorder = Recorder()
        var queue = FocusURL.Queue()
        queue.snapshotArrived(
            Self.snapshot(), focus: { recorder.focus($0, $1, $2) }, log: { recorder.log($0) })

        queue.receive(
            try Self.url("claude-monitor://focus/\(Self.third.pid)"), snapshot: Self.snapshot(),
            focus: { recorder.focus($0, $1, $2) }, log: { recorder.log($0) })

        #expect(recorder.focused.count == 1)
        let call = try #require(recorder.focused.first)
        #expect(call.session == Self.third)
        #expect(call.app == Self.iTerm)
        #expect(call.tty == "/dev/ttys033")
    }
}
