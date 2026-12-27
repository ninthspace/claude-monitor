import Foundation

/// `claude-monitor://open?path=<folder>`: brings forward the terminal tab of a session running in that
/// folder, or opens a new terminal tab or window there. `~` stands for the user's home folder.
///
/// Any app or web page can open such a link, so it only ever shows a terminal in a folder that exists:
/// nothing in the link is run, or passed to the shell in that terminal.
public enum FolderURL {
    public static let host = "open"

    public enum Action: Sendable, Equatable {
        case focus(Session)
        case open(path: String, app: TerminalApp)
        /// Why the link does nothing.
        case ignore(String)
    }

    /// `installed` is the terminal apps to choose from when no live session shows which one is in use,
    /// the preferred one first.
    public static func action(_ url: URL, snapshot: Snapshot, home: URL, installed: [TerminalApp]) -> Action {
        func ignored(_ reason: String) -> Action { .ignore("Ignored \(url.absoluteString): \(reason)") }
        guard url.scheme == FocusURL.scheme, url.host == host else { return ignored("not a folder link.") }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard var path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty else {
            return ignored("it names no folder.")
        }
        if path == "~" || path.hasPrefix("~/") { path = home.path + path.dropFirst() }
        guard path.hasPrefix("/") else { return ignored("the path is not absolute.") }
        guard let folder = canonical(path) else { return ignored("no such folder.") }

        let candidates = snapshot.sessions.filter { snapshot.terminals[$0.pid] != nil }
        let exact = candidates.filter { canonical($0.cwd) == folder }
        let inside = candidates.filter { canonical($0.cwd)?.hasPrefix(folder == "/" ? "/" : folder + "/") ?? false }
        if let session = latest(exact) ?? latest(inside) { return .focus(session) }
        guard let app = terminal(snapshot, installed: installed) else { return ignored("no terminal app was found.") }
        return .open(path: folder, app: app)
    }

    /// The folder's real path, spelled as on disk; nil for a file, a bundle such as an app, or nothing.
    static func canonical(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .canonicalPathKey])
        guard let values, values.isDirectory == true, values.isPackage != true else { return nil }
        return values.canonicalPath ?? url.path
    }

    static func latest(_ sessions: [Session]) -> Session? {
        sessions.max { ($0.statusUpdatedAt ?? .distantPast) < ($1.statusUpdatedAt ?? .distantPast) }
    }

    /// The supported terminal most live sessions run in, else the first installed one.
    static func terminal(_ snapshot: Snapshot, installed: [TerminalApp]) -> TerminalApp? {
        var counts: [TerminalApp: Int] = [:]
        for app in snapshot.terminals.values where FocusScript.kind(app) != nil { counts[app, default: 0] += 1 }
        return counts.max { ($0.value, $1.key.bundlePath) < ($1.value, $0.key.bundlePath) }?.key ?? installed.first
    }

    /// `/usr/bin/open` arguments that open a tab or window of `app` in `path`.
    public static func openArguments(path: String, app: TerminalApp) -> [String] { ["-a", app.bundlePath, path] }
}
