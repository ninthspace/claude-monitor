import Foundation

/// When to read terminal tab titles again: a session started or ended, a session's state changed
/// (at most once a second), or a minute passed.
public enum TitleRefresh {
    public static let stateChangeInterval: TimeInterval = 1
    public static let maximumAge: TimeInterval = 60

    /// `atLastRead` and `current` map each session's pid to its state. `atLastRead` holds the states at
    /// the last title read, not at the last render, so a change refused inside the one-second window
    /// is still due once the window has passed.
    public static func due(atLastRead: [Int32: String], current: [Int32: String], lastRead: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(lastRead)
        if Set(atLastRead.keys) != Set(current.keys) { return true }
        if age >= maximumAge { return true }
        return atLastRead != current && age >= stateChangeInterval
    }

    /// Keeps the states and time of the last title read. `shouldRead` is asked on every render and
    /// records a read only when it says yes, so a change refused inside the one-second window stays
    /// visible to the next render.
    public struct Tracker: Sendable {
        public private(set) var atLastRead: [Int32: String] = [:]
        public private(set) var lastRead = Date.distantPast

        public init() {}

        public mutating func shouldRead(_ current: [Int32: String], now: Date) -> Bool {
            guard TitleRefresh.due(atLastRead: atLastRead, current: current, lastRead: lastRead, now: now) else { return false }
            read(current, at: now)
            return true
        }

        /// Records a read made outside `shouldRead`, such as the one when the menu opens.
        public mutating func read(_ states: [Int32: String], at time: Date) {
            atLastRead = states
            lastRead = time
        }
    }

    /// The pid → state map `due` compares: sessions with a terminal tty.
    public static func states(_ snapshot: Snapshot) -> [Int32: String] {
        Dictionary(uniqueKeysWithValues: snapshot.sessions.filter { snapshot.ttys[$0.pid] != nil }.map { ($0.pid, $0.status) })
    }
}
