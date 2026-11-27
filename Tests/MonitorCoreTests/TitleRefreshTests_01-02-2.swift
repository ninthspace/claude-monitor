import Foundation
import Testing

@testable import MonitorCore

@Suite struct TitleRefreshTests {
    let read = Date(timeIntervalSince1970: 1_000_000)
    let states: [Int32: String] = [10: "busy", 20: "idle"]

    @Test func dueForStartedOrEndedSessionsAStateChangeAfterOneSecondAndAfterAMinute() {
        // A session started, and one ended, within the second.
        #expect(TitleRefresh.due(atLastRead: states, current: [10: "busy", 20: "idle", 30: "busy"], lastRead: read, now: read.addingTimeInterval(0.1)))
        #expect(TitleRefresh.due(atLastRead: states, current: [10: "busy"], lastRead: read, now: read.addingTimeInterval(0.1)))
        // A state change exactly 1 s after the read.
        #expect(TitleRefresh.due(atLastRead: states, current: [10: "waiting", 20: "idle"], lastRead: read, now: read.addingTimeInterval(1)))
        // No change, exactly 60 s after the read.
        #expect(TitleRefresh.due(atLastRead: states, current: states, lastRead: read, now: read.addingTimeInterval(60)))
    }

    @Test func notDueForAStateChangeInsideTheSecondOrNoChangeInsideTheMinute() {
        #expect(!TitleRefresh.due(atLastRead: states, current: [10: "waiting", 20: "idle"], lastRead: read, now: read.addingTimeInterval(0.999)))
        #expect(!TitleRefresh.due(atLastRead: states, current: states, lastRead: read, now: read.addingTimeInterval(59.999)))
    }

    @Test func aChangeRefusedInsideTheSecondIsDueOnceItHasPassed() {
        let changed: [Int32: String] = [10: "waiting", 20: "idle"]
        var tracker = TitleRefresh.Tracker()
        tracker.read(states, at: read)
        // A render 0.5 s after the read sees the change; it is refused.
        let atHalf = tracker.shouldRead(changed, now: read.addingTimeInterval(0.5))
        #expect(!atHalf)
        // The next render, at 1.0 s with no further change, reads.
        let atOne = tracker.shouldRead(changed, now: read.addingTimeInterval(1.0))
        #expect(atOne)
        #expect(tracker.atLastRead == changed)
        #expect(tracker.lastRead == read.addingTimeInterval(1.0))
    }
}
