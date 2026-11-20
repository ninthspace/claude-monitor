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

    /// Titles by pid for the snapshot's sessions: one script per terminal app, each session's tty looked up
    /// in its app's output. An app whose script fails keeps the titles in `previous`; sessions no longer
    /// live are dropped.
    public static func fetch(snapshot: Snapshot, runner: ScriptRunner, previous: [Int32: String] = [:]) -> [Int32: String] {
        var byPid = previous.filter { snapshot.ttys[$0.key] != nil }
        for app in Set(snapshot.terminals.values) {
            guard let script = script(app: app) else { continue }
            let result = runner.run(script)
            guard result.exitStatus == 0 else { continue }
            let byTty = parse(result.stdout)
            for (pid, terminal) in snapshot.terminals where terminal == app {
                if let tty = snapshot.ttys[pid] { byPid[pid] = byTty[tty] }
            }
        }
        return byPid
    }

    /// `fetch`, waited for at most `timeout` seconds; nil when it takes longer. The fetch still finishes
    /// on its own queue, and `late` receives its result.
    public static func fetch(
        snapshot: Snapshot, runner: ScriptRunner, previous: [Int32: String], within timeout: TimeInterval,
        on queue: DispatchQueue, late: @escaping @Sendable ([Int32: String]) -> Void
    ) -> [Int32: String]? {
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

/// Hands a background result either to the waiting caller or, once the caller has given up, to `late`.
final class ResultBox: @unchecked Sendable {
    let lock = NSLock()
    var value: [Int32: String]?
    var gaveUp = false

    /// Stores the result; true when the caller gave up and it must go to `late`.
    func deliver(_ result: [Int32: String]) -> Bool {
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
