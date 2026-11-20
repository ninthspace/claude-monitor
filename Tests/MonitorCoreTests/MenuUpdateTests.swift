import Foundation
import Testing

@testable import MonitorCore

@Suite("Menu update plan")
struct MenuUpdateTests {
    static func row(_ pid: Int32, _ state: String) -> Row {
        Row(pid: pid, sessionId: "s\(pid)", directory: "d\(pid)", name: nil, state: state, subagents: "0",
            terminal: "Ghostty", tooltip: "/w/d\(pid)")
    }

    static func items(_ rows: [Row], messages: [Int32: String] = [:], hooks: Bool = true) -> [MenuItemModel] {
        var snapshot = Snapshot.empty
        snapshot.rows = rows
        snapshot.hooksInstalled = hooks
        return MenuBuilder.items(snapshot: snapshot, messages: messages)
    }

    @Test("Equal lists need nothing; text-only changes update in place, open or closed")
    func noneAndInPlace() {
        let a = Self.items([Self.row(1, "idle"), Self.row(2, "busy")])
        #expect(MenuBuilder.update(from: a, to: a, menuOpen: true) == MenuUpdate.none)
        let b = Self.items([Self.row(1, "waiting"), Self.row(2, "busy")])
        #expect(MenuBuilder.update(from: a, to: b, menuOpen: true) == .inPlace)
        #expect(MenuBuilder.update(from: a, to: b, menuOpen: false) == .inPlace)
        let withMessage = Self.items([Self.row(1, "idle"), Self.row(2, "busy")], messages: [1: "m1"])
        let otherMessage = Self.items([Self.row(1, "idle"), Self.row(2, "busy")], messages: [1: "m2"])
        #expect(MenuBuilder.update(from: withMessage, to: otherMessage, menuOpen: true) == .inPlace)
        var moved = Self.row(2, "busy")
        moved.tooltip = "/w/elsewhere"
        let tooltipOnly = Self.items([Self.row(1, "idle"), moved])
        #expect(MenuBuilder.update(from: a, to: tooltipOnly, menuOpen: true) == .inPlace)
    }

    @Test("A changed shape rebuilds when closed and waits for the menu to close when open (control)")
    func shapeChanges() {
        let two = Self.items([Self.row(1, "idle"), Self.row(2, "busy")])
        let one = Self.items([Self.row(1, "idle")])
        let withMessage = Self.items([Self.row(1, "idle"), Self.row(2, "busy")], messages: [1: "m1"])
        let noHooks = Self.items([Self.row(1, "idle"), Self.row(2, "busy")], hooks: false)
        for next in [one, withMessage, noHooks] {
            #expect(MenuBuilder.update(from: two, to: next, menuOpen: false) == .rebuild)
            #expect(MenuBuilder.update(from: two, to: next, menuOpen: true) == .deferred)
        }
    }
}
