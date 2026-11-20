import Foundation

/// The subagent count a row shows: unknown (`–`) when the hooks cannot report it, otherwise a number.
public enum SubagentCount: Sendable, Equatable {
    case unknown
    case count(Int)

    public var text: String {
        switch self {
        case .unknown: return "–"
        case .count(let n): return String(n)
        }
    }
}

/// What the menu-bar title shows.
public struct TitleModel: Sendable, Equatable {
    public static let symbol = "✳"
    /// The waiting count, nil when no session waits.
    public var count: Int?
    /// True when the title is drawn in the alert style.
    public var alert: Bool

    public var text: String { count.map { "\(Self.symbol) \($0)" } ?? Self.symbol }
}

public enum Summary {
    /// Sessions that need attention: those whose status is `waiting`.
    public static func attentionCount(_ sessions: [Session]) -> Int {
        sessions.filter { $0.status == "waiting" }.count
    }

    public static func title(attention: Int) -> TitleModel {
        attention > 0 ? TitleModel(count: attention, alert: true) : TitleModel(count: nil, alert: false)
    }
}

/// One menu row.
public struct Row: Sendable, Equatable {
    public var pid: Int32
    public var sessionId: String
    /// The last path component of `cwd`.
    public var directory: String
    /// The session's name, shown only when another live session shares its `cwd`.
    public var name: String?
    public var state: String
    public var subagents: String
    /// The terminal app's name, `—` when none is known.
    public var terminal: String
    /// The full `cwd`.
    public var tooltip: String
    /// The session file's `status` and `waitingFor`, and the subagent count when it is known.
    public var status: String = ""
    public var waitingFor: String? = nil
    public var subagentCount: Int? = nil
    /// The descriptions of the session's running background tasks.
    public var background: [String] = []
}

public enum RowModel {
    public static let noTerminal = "—"

    public static func rows(
        _ sessions: [Session], counts: [String: SubagentCount], terminals: [Int32: String],
        background: [String: [String]] = [:]
    ) -> [Row] {
        var perCwd: [String: Int] = [:]
        for session in sessions { perCwd[session.cwd, default: 0] += 1 }
        return sessions.sorted(by: order).map { session in
            let last = (session.cwd as NSString).lastPathComponent
            return Row(
                pid: session.pid,
                sessionId: session.sessionId,
                directory: last.isEmpty ? session.cwd : last,
                name: (perCwd[session.cwd] ?? 0) > 1 ? session.name : nil,
                state: stateText(session),
                subagents: (counts[session.sessionId] ?? .unknown).text,
                terminal: terminals[session.pid] ?? noTerminal,
                tooltip: session.cwd,
                status: session.status,
                waitingFor: session.waitingFor,
                subagentCount: { if case .count(let n) = counts[session.sessionId] { return n } else { return nil } }(),
                background: background[session.sessionId] ?? []
            )
        }
    }

    static func stateText(_ session: Session) -> String {
        if session.status == "waiting", let reason = session.waitingFor, !reason.isEmpty {
            return "waiting — \(reason)"
        }
        return session.status
    }

    static func group(_ status: String) -> Int {
        switch status {
        case "waiting": return 0
        case "busy": return 1
        case "idle": return 2
        default: return 3
        }
    }

    /// Waiting, busy, idle, then other statuses; within a group the most recently updated first,
    /// sessions with no `statusUpdatedAt` last, then by pid.
    static func order(_ a: Session, _ b: Session) -> Bool {
        let ga = group(a.status), gb = group(b.status)
        if ga != gb { return ga < gb }
        switch (a.statusUpdatedAt, b.statusUpdatedAt) {
        case let (x?, y?) where x != y: return x > y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a.pid < b.pid
        }
    }
}
