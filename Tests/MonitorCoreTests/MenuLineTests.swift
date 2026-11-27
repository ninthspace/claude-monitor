import Foundation
import Testing

@testable import MonitorCore

@Suite("Session rows: waiting pinned, state, suffix, detail, badge, tooltip")
struct MenuLineTests {
    static func row(_ pid: Int32, _ status: String, directory: String = "d", name: String? = nil,
                    waitingFor: String? = nil, subagents: SubagentCount = .count(0), terminal: String = "Ghostty") -> Row {
        var count: Int?
        if case .count(let n) = subagents { count = n }
        return Row(pid: pid, sessionId: "s\(pid)", directory: directory, name: name, state: status,
                   subagents: subagents.text, terminal: terminal, tooltip: "/w/\(directory)",
                   status: status, waitingFor: waitingFor, subagentCount: count)
    }

    static func snapshot(_ rows: [Row]) -> Snapshot {
        var snapshot = Snapshot.empty
        snapshot.rows = rows
        snapshot.hooksInstalled = true
        return snapshot
    }

    static func pids(_ items: [MenuItemModel]) -> [String] {
        items.map { item in
            switch item {
            case .session(let line): return String(line.row.pid)
            case .separator: return "—"
            case .info(let text): return text
            case .command(_, let text, _): return text
            case .quit: return "quit"
            }
        }
    }

    @Test("Waiting rows come first with one separator after them; no such separator when none waits (control)")
    func waitingPinned() {
        let rows = [Self.row(1, "busy"), Self.row(2, "waiting"), Self.row(3, "idle"), Self.row(4, "waiting")]
        #expect(Self.pids(MenuBuilder.items(snapshot: Self.snapshot(rows))) == ["2", "4", "—", "1", "3", "—", "quit"])
        let none = [Self.row(1, "busy"), Self.row(3, "idle")]
        #expect(Self.pids(MenuBuilder.items(snapshot: Self.snapshot(none))) == ["1", "3", "—", "quit"])
        let all = [Self.row(2, "waiting")]
        #expect(Self.pids(MenuBuilder.items(snapshot: Self.snapshot(all))) == ["2", "—", "quit"])
    }

    @Test("Each group is sorted A to Z by directory ignoring case, then by short name, then by pid")
    func alphabeticalGroups() {
        let rows = [
            Self.row(1, "idle", directory: "Stagekeeper"), Self.row(2, "busy", directory: "lbox"),
            Self.row(3, "waiting", directory: "web-api", name: "web-api-1d"),
            Self.row(4, "idle", directory: "Claude-monitor"), Self.row(5, "waiting", directory: "git"),
            Self.row(6, "waiting", directory: "web-api", name: "web-api-0e"),
            Self.row(7, "idle", directory: "lbox"),
        ]
        #expect(Self.pids(MenuBuilder.items(snapshot: Self.snapshot(rows))) == ["5", "6", "3", "—", "4", "2", "7", "1", "—", "quit"])
    }

    @Test("Style follows status; detail is waitingFor, waiting, the status text or nil; suffix drops a leading directory-")
    func styleDetailSuffix() {
        let waiting = MenuBuilder.line(Self.row(1, "waiting", waitingFor: "input needed"), message: nil)
        #expect(waiting.style == .waiting)
        #expect(waiting.detail == nil)
        #expect(MenuBuilder.line(Self.row(1, "waiting"), message: nil).detail == nil)
        #expect(MenuBuilder.line(Self.row(1, "waiting", waitingFor: ""), message: nil).detail == nil)
        #expect(MenuBuilder.line(Self.row(1, "waiting", waitingFor: "permission to run Bash"), message: nil).detail == "permission to run Bash")
        let busy = MenuBuilder.line(Self.row(1, "busy"), message: nil)
        #expect(busy.style == .busy && busy.detail == nil)
        let idle = MenuBuilder.line(Self.row(1, "idle"), message: nil)
        #expect(idle.style == .idle && idle.detail == nil)
        let compacting = MenuBuilder.line(Self.row(1, "compacting"), message: nil)
        #expect(compacting.style == .other && compacting.detail == "compacting")
        let shared = MenuBuilder.line(Self.row(1, "idle", directory: "claude-monitor", name: "claude-monitor-5c"), message: nil)
        #expect(shared.title == "claude-monitor")
        #expect(shared.suffix == "5c")
        #expect(MenuBuilder.line(Self.row(1, "idle", directory: "claude-monitor", name: "review"), message: nil).suffix == "review")
        #expect(MenuBuilder.line(Self.row(1, "idle", directory: "claude-monitor"), message: nil).suffix == nil)
    }

    @Test("The badge is the running subagent count, nil for 0 and unknown; the tooltip is cwd then terminal")
    func badgeAndTooltip() {
        #expect(MenuBuilder.line(Self.row(1, "busy", subagents: .count(2)), message: nil).badge == 2)
        #expect(MenuBuilder.line(Self.row(1, "busy", subagents: .count(0)), message: nil).badge == nil)
        #expect(MenuBuilder.line(Self.row(1, "busy", subagents: .unknown), message: nil).badge == nil)
        #expect(MenuBuilder.line(Self.row(1, "idle", directory: "lbox"), message: nil).tooltip == "/w/lbox\nGhostty")
        #expect(MenuBuilder.line(Self.row(1, "idle", directory: "lbox", terminal: RowModel.noTerminal), message: nil).tooltip == "/w/lbox\nno terminal found")
    }

    @Test("A row that is not waiting is background when a subagent runs or its status is shell; waiting wins")
    func backgroundStyle() {
        let agents = MenuBuilder.line(Self.row(1, "idle", subagents: .count(1)), message: nil)
        #expect(agents.style == .background && agents.detail == nil)
        #expect(MenuBuilder.line(Self.row(1, "busy", subagents: .count(2)), message: nil).style == .background)
        let shell = MenuBuilder.line(Self.row(1, "shell"), message: nil)
        #expect(shell.style == .background && shell.detail == nil)
        #expect(MenuBuilder.line(Self.row(1, "waiting", subagents: .count(3)), message: nil).style == .waiting)
        #expect(MenuBuilder.line(Self.row(1, "busy", subagents: .count(0)), message: nil).style == .busy)
        #expect(MenuBuilder.line(Self.row(1, "idle", subagents: .unknown), message: nil).style == .idle)
        #expect(MenuBuilder.text(shell).hasPrefix("◉ "))
    }

    @Test("RowModel carries status, waitingFor and the known subagent count into each row")
    func rowCarriesFields() {
        let session = Session(pid: 9, sessionId: "s9", cwd: "/w/x", status: "waiting", waitingFor: "input needed")
        let row = RowModel.rows([session], counts: ["s9": .count(3)], terminals: [:])[0]
        #expect(row.status == "waiting" && row.waitingFor == "input needed" && row.subagentCount == 3)
        #expect(RowModel.rows([session], counts: [:], terminals: [:])[0].subagentCount == nil)
    }
}
