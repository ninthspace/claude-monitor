import Foundation

/// `claude-monitor://focus/<pid>`: brings that session's terminal tab forward, as clicking its menu row does.
public enum FocusURL {
    public static let scheme = "claude-monitor"

    /// Calls `focus` with the session, its terminal app and its tty when `url` names a live session's pid;
    /// otherwise calls `log` with the reason. A nil snapshot (none taken yet) is logged too; `Queue` holds such URLs.
    public static func handle(
        _ url: URL, snapshot: Snapshot?, focus: (Session, TerminalApp?, String?) -> Void, log: (String) -> Void
    ) {
        guard url.scheme == scheme, url.host == "focus" else {
            return log("Ignored \(url.absoluteString): not a focus link.")
        }
        let text = url.lastPathComponent
        guard !text.isEmpty, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber), let pid = Int32(text) else {
            return log("Ignored \(url.absoluteString): \"\(text)\" is not a pid.")
        }
        guard let snapshot else { return log("Ignored \(url.absoluteString): no sessions read yet.") }
        guard let session = snapshot.sessions.first(where: { $0.pid == pid }) else {
            return log("Ignored \(url.absoluteString): no live session with pid \(pid).")
        }
        focus(session, snapshot.terminals[pid], snapshot.ttys[pid])
    }

    /// Holds URLs that arrive before the first snapshot (a link that launched the app), and handles them
    /// once it arrives.
    public struct Queue: Sendable {
        var held: [URL] = []

        public init() {}

        public mutating func receive(
            _ url: URL, snapshot: Snapshot?, focus: (Session, TerminalApp?, String?) -> Void, log: (String) -> Void
        ) {
            guard let snapshot else { return held.append(url) }
            FocusURL.handle(url, snapshot: snapshot, focus: focus, log: log)
        }

        public mutating func snapshotArrived(
            _ snapshot: Snapshot, focus: (Session, TerminalApp?, String?) -> Void, log: (String) -> Void
        ) {
            let urls = held
            held = []
            for url in urls { FocusURL.handle(url, snapshot: snapshot, focus: focus, log: log) }
        }
    }
}
