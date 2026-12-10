import Foundation

/// The tab titles each terminal app shows, read by AppleScript and keyed by tty.
public enum TabTitles {
    /// A script printing one `tty<TAB>title` line per terminal, session or tab; nil for other apps.
    /// `tab` inside a terminal's `tell` block names its tab class, so the separator is `character id 9`.
    public static func script(app: TerminalApp) -> String? {
        switch FocusScript.kind(app) {
        case .ghostty:
            return """
                tell application "Ghostty"
                    -- A tab's name is the name the user gave it, or its focused terminal's title.
                    -- Two Apple events per window: the tabs' names, and each tab's terminals' ttys.
                    set out to ""
                    repeat with w in windows
                        set tabNames to name of every tab of w
                        set tabTtys to tty of every terminal of every tab of w
                        -- A tab opened or closed between the two reads would misalign them.
                        if (count of tabNames) is not (count of tabTtys) then error "tabs changed while reading titles"
                        repeat with i from 1 to count of tabNames
                            repeat with t in (item i of tabTtys)
                                set out to out & t & (character id 9) & (item i of tabNames) & linefeed
                            end repeat
                        end repeat
                    end repeat
                    return out
                end tell
                """
        case .iTerm:
            return """
                tell application id "com.googlecode.iterm2"
                    set out to ""
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                set out to out & (tty of s) & (character id 9) & (name of s) & linefeed
                            end repeat
                        end repeat
                    end repeat
                    return out
                end tell
                """
        case .terminal:
            return """
                tell application id "com.apple.Terminal"
                    set out to ""
                    repeat with w in windows
                        repeat with t in tabs of w
                            set out to out & (tty of t) & (character id 9) & (custom title of t) & linefeed
                        end repeat
                    end repeat
                    return out
                end tell
                """
        case nil:
            return nil
        }
    }

    /// tty → title, without the status glyph Claude puts in front (`✳ `, `◑ `).
    public static func parse(_ output: String) -> [String: String] {
        var titles: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let tabIndex = line.firstIndex(of: "\t") else { continue }
            let tty = line[..<tabIndex].trimmingCharacters(in: .whitespaces)
            var title = Substring(line[line.index(after: tabIndex)...])
            // Claude prefixes its titles with a status symbol (✳, ◑); other leading text is kept.
            while let first = title.unicodeScalars.first,
                first.properties.generalCategory == .otherSymbol || first == " "
            {
                title = title.dropFirst()
            }
            let cleaned = title.trimmingCharacters(in: .whitespaces)
            guard !tty.isEmpty, !cleaned.isEmpty else { continue }
            titles[tty] = cleaned
        }
        return titles
    }

    /// Every tty the output lists, whether or not its title is empty.
    public static func ttys(_ output: String) -> Set<String> {
        var ttys: Set<String> = []
        for line in output.split(whereSeparator: \.isNewline) {
            guard let tabIndex = line.firstIndex(of: "\t") else { continue }
            let tty = line[..<tabIndex].trimmingCharacters(in: .whitespaces)
            if !tty.isEmpty { ttys.insert(tty) }
        }
        return ttys
    }

    /// Titles and tabless sessions by pid for the snapshot's sessions: one script per terminal app, each
    /// session's tty looked up in its app's output. A session is tabless when its app's script succeeded
    /// and listed no terminal with its tty. An app whose script fails keeps what `previous` says about its
    /// sessions; sessions no longer live are dropped.
    public static func fetch(snapshot: Snapshot, runner: ScriptRunner, previous: TabRead = TabRead()) -> TabRead {
        var read = TabRead(
            titles: previous.titles.filter { snapshot.ttys[$0.key] != nil },
            tabless: previous.tabless.filter { snapshot.ttys[$0] != nil })
        for app in Set(snapshot.terminals.values) {
            guard let script = script(app: app) else { continue }
            let result = runner.run(script)
            guard result.exitStatus == 0 else { continue }
            let byTty = parse(result.stdout)
            let listed = ttys(result.stdout)
            for (pid, terminal) in snapshot.terminals where terminal == app {
                guard let tty = snapshot.ttys[pid] else { continue }
                read.titles[pid] = byTty[tty]
                if listed.contains(tty) { read.tabless.remove(pid) } else { read.tabless.insert(pid) }
            }
        }
        return read
    }

    /// `fetch`, waited for at most `timeout` seconds; nil when it takes longer. The fetch still finishes
    /// on its own queue, and `late` receives its result.
    public static func fetch(
        snapshot: Snapshot, runner: ScriptRunner, previous: TabRead, within timeout: TimeInterval,
        on queue: DispatchQueue, late: @escaping @Sendable (TabRead) -> Void
    ) -> TabRead? {
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        queue.async {
            let result = fetch(snapshot: snapshot, runner: runner, previous: previous)
            if box.deliver(result) { late(result) }
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .success { return box.value }
        return box.timeOut() ? nil : box.value
    }
}

/// What one read of the terminal apps found: each session's tab title, and the sessions whose terminal
/// app has no tab with their tty (the tab was closed but the process still runs).
public struct TabRead: Sendable, Equatable {
    public var titles: [Int32: String]
    public var tabless: Set<Int32>

    public init(titles: [Int32: String] = [:], tabless: Set<Int32> = []) {
        self.titles = titles
        self.tabless = tabless
    }
}

/// Hands a background result either to the waiting caller or, once the caller has given up, to `late`.
final class ResultBox: @unchecked Sendable {
    let lock = NSLock()
    var value: TabRead?
    var gaveUp = false

    /// Stores the result; true when the caller gave up and it must go to `late`.
    func deliver(_ result: TabRead) -> Bool {
        lock.lock(); defer { lock.unlock() }
        value = result
        return gaveUp
    }

    /// Marks the caller as gone; false when the result arrived in the meantime.
    func timeOut() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if value != nil { return false }
        gaveUp = true
        return true
    }
}
