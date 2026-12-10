import Foundation

/// How a session row is marked. `background`: not waiting, and a subagent or a background shell is
/// running (subagent count above 0, or Claude Code's status `shell`) — the Work Deck's teal rule.
public enum SessionStyle: String, Sendable, Equatable {
    case waiting, background, busy, idle, other
}

/// One session row of the menu.
public struct SessionLine: Sendable, Equatable {
    public var row: Row
    public var style: SessionStyle
    /// The directory.
    public var title: String
    /// What tells two sessions in one directory apart: the name without a leading `<directory>-`.
    public var suffix: String?
    /// What a waiting session needs, or the status text of an `other` session.
    public var detail: String?
    /// The running subagent count, nil when it is 0 or unknown.
    public var badge: Int?
    /// The number of running background tasks (shells), nil when there are none.
    public var shells: Int? = nil
    /// The full `cwd`, the terminal on a second line, and the background shells on a third when there are any.
    public var tooltip: String
    /// The row's Automation permission message.
    public var message: String?
    /// The terminal tab's title, shown on a second line.
    public var subtitle: String? = nil
    /// The session's terminal app has no tab with its tty: clicking the row offers to end the session.
    public var tabless = false
}

/// One item of the status item's menu.
public enum MenuItemModel: Sendable, Equatable {
    case session(SessionLine)
    case info(String)
    /// A clickable item that is not a session, and whether it can be clicked now.
    case command(MenuCommand, String, enabled: Bool)
    case separator
    case quit
}

/// What a `.command` item does.
public enum MenuCommand: String, Sendable, Equatable {
    case checkForUpdates, installUpdate
}

/// Where update checking stands, for the menu.
public enum UpdateMenuState: Sendable, Equatable {
    case idle
    case checking
    /// A newer version, shown as `latest`.
    case available(latest: String)
    case installing
}

public enum MenuBuilder {
    public static let hooksNotInstalled = "Hooks not installed — run install.sh"
    public static let noSessions = "No Claude sessions"
    /// The second line of a session whose terminal tab is gone.
    public static let noTab = "No terminal tab — click to end this session"
    /// Marks the background-task count in a row's badge.
    public static let shellMark = "▸"

    /// The row's badge text: the subagent count, the background-task count after `shellMark`, or both.
    public static func badgeText(_ line: SessionLine) -> String? {
        switch (line.badge, line.shells) {
        case let (agents?, shells?): return "\(agents)  \(shellMark)\(shells)"
        case let (agents?, nil): return "\(agents)"
        case let (nil, shells?): return "\(shellMark)\(shells)"
        case (nil, nil): return nil
        }
    }

    /// Waiting rows first and a separator after them, then the other rows, each group A to Z, then the
    /// notices, the update items, the installed version (greyed) and Quit. `messages` holds a row's permission message by pid.
    public static func items(
        snapshot: Snapshot, messages: [Int32: String] = [:], titles: [Int32: String] = [:],
        tabless: Set<Int32> = [], update: UpdateMenuState? = nil, version: String? = nil
    ) -> [MenuItemModel] {
        let lines = snapshot.rows.map { row -> SessionLine in
            var line = line(row, message: messages[row.pid])
            line.subtitle = titles[row.pid].map(shortened)
            if tabless.contains(row.pid) {
                line.tabless = true
                line.subtitle = noTab
                line.tooltip += "\nNo terminal tab has this session's tty"
            }
            return line
        }
        let waiting = lines.filter { $0.style == .waiting }.sorted(by: alphabetical)
        let others = lines.filter { $0.style != .waiting }.sorted(by: alphabetical)
        var items: [MenuItemModel] = waiting.map { .session($0) }
        if !waiting.isEmpty && !others.isEmpty { items.append(.separator) }
        items += others.map { .session($0) }
        if snapshot.rows.isEmpty { items.append(.info(noSessions)) }
        if !snapshot.hooksInstalled { items.append(.info(hooksNotInstalled)) }
        items.append(.separator)
        if let update { items += updateItems(update) }
        if let version { items.append(.info("Version \(version)")) }
        items.append(.quit)
        return items
    }

    public static let checkForUpdates = "Check for Updates…"
    public static let checkingForUpdates = "Checking for Updates…"
    public static let installingUpdate = "Installing Update…"

    /// The update items above Quit: an install item when a newer version is known, then the check item.
    static func updateItems(_ state: UpdateMenuState) -> [MenuItemModel] {
        switch state {
        case .idle: return [.command(.checkForUpdates, checkForUpdates, enabled: true)]
        case .checking: return [.command(.checkForUpdates, checkingForUpdates, enabled: false)]
        case .available(let latest):
            return [
                .command(.installUpdate, "Update Available: Install \(latest)…", enabled: true),
                .command(.checkForUpdates, checkForUpdates, enabled: true),
            ]
        case .installing: return [.command(.installUpdate, installingUpdate, enabled: false)]
        }
    }

    /// A to Z by directory ignoring case, then by the short name telling sessions in one directory apart,
    /// then by pid.
    static func alphabetical(_ a: SessionLine, _ b: SessionLine) -> Bool {
        let byTitle = a.title.localizedStandardCompare(b.title)
        if byTitle != .orderedSame { return byTitle == .orderedAscending }
        let bySuffix = (a.suffix ?? "").localizedStandardCompare(b.suffix ?? "")
        if bySuffix != .orderedSame { return bySuffix == .orderedAscending }
        return a.row.pid < b.row.pid
    }

    /// The longest tab title shown; a title drawn on the row's second line widens the menu to fit it.
    public static let subtitleLimit = 60

    /// A title cut to `subtitleLimit` characters, the last of them "…".
    public static func shortened(_ title: String) -> String {
        title.count <= subtitleLimit ? title : String(title.prefix(subtitleLimit - 1)) + "…"
    }

    public static func line(_ row: Row, message: String?) -> SessionLine {
        let style: SessionStyle
        switch row.status {
        case "waiting": style = .waiting
        case _ where (row.subagentCount ?? 0) > 0 || row.status == "shell": style = .background
        case "busy": style = .busy
        case "idle": style = .idle
        default: style = .other
        }
        let detail: String?
        switch style {
        // The dot, bold title and pinned place already say a session waits; only other reasons are shown.
        case .waiting: detail = row.waitingFor.flatMap { $0.isEmpty || $0 == "input needed" ? nil : $0 }
        case .other: detail = row.status.isEmpty ? nil : row.status
        case .background, .busy, .idle: detail = nil
        }
        let suffix = row.name.map { name in
            name.hasPrefix(row.directory + "-") ? String(name.dropFirst(row.directory.count + 1)) : name
        }
        let badge = row.subagentCount.flatMap { $0 > 0 ? $0 : nil }
        let terminal = row.terminal == RowModel.noTerminal ? "no terminal found" : row.terminal
        var tooltip = "\(row.tooltip)\n\(terminal)"
        if !row.background.isEmpty { tooltip += "\nBackground: " + row.background.joined(separator: "; ") }
        var line = SessionLine(
            row: row, style: style, title: row.directory, suffix: suffix, detail: detail, badge: badge,
            tooltip: tooltip, message: message)
        line.shells = row.background.isEmpty ? nil : row.background.count
        return line
    }

    /// The row as one line of text, for `claude-monitor debug-menu`.
    public static func text(_ line: SessionLine) -> String {
        let mark: String
        switch line.style {
        case .waiting: mark = "●!"
        case .background: mark = "◉ "
        case .busy: mark = "● "
        case .idle, .other: mark = "○ "
        }
        var text = "\(mark) \(line.title)"
        if let suffix = line.suffix { text += " \(suffix)" }
        if let detail = line.detail { text += " — \(detail)" }
        if let badge = line.badge { text += "  [\(badge)]" }
        if let shells = line.shells { text += "  [\(MenuBuilder.shellMark)\(shells)]" }
        if let subtitle = line.subtitle { text += "\n     \(subtitle)" }
        return text
    }

    /// The menu as plain lines, for `claude-monitor debug-menu`.
    public static func lines(_ items: [MenuItemModel]) -> [String] {
        items.map { item in
            switch item {
            case .session(let line): return line.message.map { "\(text(line))  {\($0)}" } ?? text(line)
            case .info(let text): return text
            case .command(_, let text, let enabled): return enabled ? text : "(\(text))"
            case .separator: return "—"
            case .quit: return "Quit"
            }
        }
    }
}

/// How the open or closed menu should change from one item list to the next.
public enum MenuUpdate: Sendable, Equatable {
    case none
    /// Same items in the same places; only titles, tooltips or message lines change.
    case inPlace
    /// Rebuild now (the menu is closed).
    case rebuild
    /// Rebuild when the menu closes: rebuilding an open menu leaves it at its old height.
    case deferred
}

extension MenuBuilder {
    public static func update(from old: [MenuItemModel], to new: [MenuItemModel], menuOpen: Bool) -> MenuUpdate {
        if old == new { return .none }
        if shape(old) == shape(new) { return .inPlace }
        return menuOpen ? .deferred : .rebuild
    }

    /// Each item's kind, and for a session row whether it has a message line (an extra menu item).
    static func shape(_ items: [MenuItemModel]) -> [String] {
        items.map { item in
            switch item {
            case .session(let line):
                // A message adds a menu item and a subtitle adds a line: both change the menu's height.
                return "session" + (line.message == nil ? "" : "+message") + (line.subtitle == nil ? "" : "+subtitle")
            case .info: return "info"
            case .command(let command, _, _): return "command-\(command.rawValue)"
            case .separator: return "separator"
            case .quit: return "quit"
            }
        }
    }
}
