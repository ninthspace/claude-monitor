import Foundation
import Testing

@testable import MonitorCore

@Suite("Tab titles under each session")
struct TabTitlesTests {
    static let ghostty = FocusTests.ghostty
    static let iTerm = FocusTests.iTerm
    static let terminal = FocusTests.terminal

    @Test("Each terminal app's script prints tty, a tab written as character id 9, and its title; other apps none")
    func scripts() throws {
        let expected: [(TerminalApp, String)] = [
            (Self.ghostty, "set out to out & t & (character id 9) & (item i of tabNames)"),
            (Self.iTerm, "(tty of s) & (character id 9) & (name of s)"),
            (Self.terminal, "(tty of t) & (character id 9) & (custom title of t)"),
        ]
        for (app, line) in expected {
            let script = try #require(TabTitles.script(app: app), "\(app.name)")
            #expect(script.contains(line), "\(app.name):\n\(script)")
        }
        #expect(TabTitles.script(app: FocusTests.code) == nil)
        let ghostty = try #require(TabTitles.script(app: Self.ghostty))
        #expect(ghostty.contains("set tabNames to name of every tab of w"), "\(ghostty)")
        #expect(ghostty.contains("set tabTtys to tty of every terminal of every tab of w"), "\(ghostty)")
        #expect(ghostty.contains("if (count of tabNames) is not (count of tabTtys) then error"), "\(ghostty)")
        // Control: the terminal's own title is not what a row shows.
        #expect(!ghostty.contains("name of term"), "\(ghostty)")
        #expect(!ghostty.contains("name of every terminal"), "\(ghostty)")
    }

    @Test("parse strips Claude's status glyph, skips lines without a tab or a title, keeps the last of a repeated tty")
    func parse() {
        let output = "/dev/ttys001\t✳ Fix the login form\n/dev/ttys002\t◑  Billing  \nno tab here\n/dev/ttys003\t✳ \n/dev/ttys001\tSecond title\n/dev/ttys004\t…/code/website\n"
        #expect(TabTitles.parse(output) == [
            "/dev/ttys001": "Second title",
            "/dev/ttys002": "Billing",
            "/dev/ttys004": "…/code/website",
        ])
        let kept = "/dev/ttys005\t~/x\n/dev/ttys006\t[WIP] fix\n/dev/ttys007\t#42 fix\n"
        #expect(TabTitles.parse(kept) == ["/dev/ttys005": "~/x", "/dev/ttys006": "[WIP] fix", "/dev/ttys007": "#42 fix"])
    }

    static func snapshot() -> Snapshot {
        var snapshot = Snapshot.empty
        snapshot.terminals = [10: Self.ghostty, 11: Self.ghostty, 12: Self.iTerm]
        snapshot.ttys = [10: "/dev/ttys010", 11: "/dev/ttys011", 12: "/dev/ttys012"]
        return snapshot
    }

    @Test("fetch maps each session's tty to its app's title; a failing app keeps earlier titles; ended sessions drop")
    func fetch() {
        final class Runner: ScriptRunner, @unchecked Sendable {
            func run(_ script: String) -> (exitStatus: Int32, stdout: String, stderr: String) {
                if script.contains("Ghostty") { return (0, "/dev/ttys010\t✳ First\n/dev/ttys011\tSecond\n", "") }
                return (1, "", "Not authorized to send Apple events to iTerm. (-1743)")
            }
        }
        let read = TabTitles.fetch(
            snapshot: Self.snapshot(), runner: Runner(), previous: TabRead(titles: [12: "Kept", 99: "Gone"]))
        #expect(read.titles == [10: "First", 11: "Second", 12: "Kept"])
        #expect(read.tabless.isEmpty)
    }

    @Test("fetch within a timeout returns the titles when the read is quick, and nil plus a late delivery when it is slow")
    func fetchWithin() {
        final class Runner: ScriptRunner, @unchecked Sendable {
            let delay: useconds_t
            init(_ delay: useconds_t) { self.delay = delay }
            func run(_ script: String) -> (exitStatus: Int32, stdout: String, stderr: String) {
                usleep(delay)
                return (0, "/dev/ttys010\tFresh\n", "")
            }
        }
        let queue = DispatchQueue(label: "test.titles")
        let quick = TabTitles.fetch(snapshot: Self.snapshot(), runner: Runner(10_000), previous: TabRead(), within: 0.5,
                                    on: queue, late: { _ in Issue.record("quick read delivered late") })
        #expect(quick?.titles[10] == "Fresh")
        let lateArrived = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var lateTitles: [Int32: String] = [:]
        let slow = TabTitles.fetch(snapshot: Self.snapshot(), runner: Runner(300_000), previous: TabRead(), within: 0.1,
                                   on: queue, late: { lateTitles = $0.titles; lateArrived.signal() })
        #expect(slow == nil)
        #expect(lateArrived.wait(timeout: .now() + 5) == .success)
        #expect(lateTitles[10] == "Fresh")
    }

    @Test("A session is tabless when its app's read succeeds without its tty; a tty with an empty title still has a tab")
    func tabless() {
        final class Runner: ScriptRunner, @unchecked Sendable {
            let ghostty: String
            init(_ ghostty: String) { self.ghostty = ghostty }
            func run(_ script: String) -> (exitStatus: Int32, stdout: String, stderr: String) {
                if script.contains("Ghostty") { return (0, ghostty, "") }
                return (1, "", "Not authorized to send Apple events to iTerm. (-1743)")
            }
        }
        // ttys010 has a tab with an empty title; ttys011 is not listed.
        let read = TabTitles.fetch(
            snapshot: Self.snapshot(), runner: Runner("/dev/ttys010\t\n/dev/ttys099\tOther\n"),
            previous: TabRead(tabless: [12, 99]))
        #expect(read.tabless == [11, 12], "11 missing from Ghostty; 12 kept because iTerm's read failed; 99 ended")
        #expect(read.titles.isEmpty)
        // The tab comes back: the session is no longer tabless.
        let again = TabTitles.fetch(
            snapshot: Self.snapshot(), runner: Runner("/dev/ttys010\tA\n/dev/ttys011\tB\n"), previous: read)
        #expect(again.tabless == [12])
        // Ghostty with no windows at all: every Ghostty session is tabless.
        #expect(TabTitles.fetch(snapshot: Self.snapshot(), runner: Runner(""), previous: TabRead()).tabless == [10, 11])
    }

    @Test("A tabless row shows the no-tab line and tooltip in place of a title; others are unchanged")
    func tablessRows() {
        var snapshot = Snapshot.empty
        snapshot.hooksInstalled = true
        snapshot.rows = [MenuLineTests.row(1, "idle"), MenuLineTests.row(2, "idle")]
        let items = MenuBuilder.items(snapshot: snapshot, titles: [1: "Stale", 2: "Topic"], tabless: [1])
        guard case .session(let first) = items[0], case .session(let second) = items[1] else {
            Issue.record("session items"); return
        }
        #expect(first.tabless)
        #expect(first.subtitle == MenuBuilder.noTab)
        #expect(first.tooltip.hasSuffix("No terminal tab has this session's tty"))
        #expect(!second.tabless)
        #expect(second.subtitle == "Topic")
    }

    @Test("A title over 60 characters is cut to 59 and an ellipsis; one of 60 or fewer is kept")
    func longTitlesShortened() {
        var snapshot = Snapshot.empty
        snapshot.rows = [MenuLineTests.row(1, "idle"), MenuLineTests.row(2, "idle")]
        let long = String(repeating: "a", count: 61)
        let exact = String(repeating: "b", count: 60)
        let items = MenuBuilder.items(snapshot: snapshot, titles: [1: long, 2: exact])
        guard case .session(let first) = items[0], case .session(let second) = items[1] else {
            Issue.record("session items"); return
        }
        #expect(first.subtitle == String(repeating: "a", count: 59) + "…")
        #expect(second.subtitle == exact)
    }

    @Test("items carry each row's title as its subtitle; a subtitle-only change updates in place")
    func subtitles() {
        var snapshot = Snapshot.empty
        snapshot.hooksInstalled = true
        snapshot.rows = [MenuLineTests.row(1, "idle"), MenuLineTests.row(2, "busy")]
        let without = MenuBuilder.items(snapshot: snapshot)
        let with = MenuBuilder.items(snapshot: snapshot, titles: [1: "Topic one"])
        guard case .session(let first) = with[0], case .session(let second) = with[1] else {
            Issue.record("session items"); return
        }
        #expect(first.subtitle == "Topic one")
        #expect(second.subtitle == nil)
        // A subtitle appearing adds a line: rebuild after the menu closes, never while it is open.
        #expect(MenuBuilder.update(from: without, to: with, menuOpen: true) == .deferred)
        #expect(MenuBuilder.update(from: without, to: with, menuOpen: false) == .rebuild)
        #expect(MenuBuilder.update(from: with, to: without, menuOpen: true) == .deferred, "subtitle disappearing")
        let changed = MenuBuilder.items(snapshot: snapshot, titles: [1: "Topic two"])
        #expect(MenuBuilder.update(from: with, to: changed, menuOpen: true) == .inPlace)
    }
}
