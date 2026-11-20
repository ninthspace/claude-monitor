import Foundation

/// What happened when a row was clicked.
public enum FocusOutcome: Sendable, Equatable {
    case focused
    case noMatch
    case scriptingDisabled
    case permissionDenied
    case failed(String)
}

/// The AppleScript that brings the terminal tab holding a tty to the front, and how to read its result.
public enum FocusScript {
    public static let noMatchText = "no match"

    public enum Kind: Sendable { case ghostty, iTerm, terminal }

    public static func kind(_ app: TerminalApp) -> Kind? {
        switch app.bundleIdentifier {
        case "com.mitchellh.ghostty": return .ghostty
        case "com.googlecode.iterm2": return .iTerm
        case "com.apple.Terminal": return .terminal
        default: break
        }
        switch app.name {
        case "Ghostty": return .ghostty
        case "iTerm", "iTerm2": return .iTerm
        case "Terminal": return .terminal
        default: return nil
        }
    }

    /// An AppleScript string literal.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The script for Ghostty, iTerm or Terminal; nil for any other app. It prints nothing when it focused
    /// the tab and `no match` when no terminal, session or tab has the tty.
    public static func script(app: TerminalApp, tty: String) -> String? {
        guard let kind = kind(app) else { return nil }
        let t = quoted(tty)
        switch kind {
        case .ghostty:
            return """
                tell application "Ghostty"
                    repeat with w in windows
                        repeat with tb in tabs of w
                            repeat with term in terminals of tb
                                if tty of term is \(t) then
                                    -- w, tb and term are positional references (window 2, tab 3 of
                                    -- window 2): read the ids now, before selecting reorders the windows.
                                    set wid to id of w
                                    set tid to id of tb
                                    set mid to id of term
                                    select tab (tab id tid of window id wid)
                                    activate window (window id wid)
                                    focus (terminal id mid)
                                    activate
                                    return
                                end if
                            end repeat
                        end repeat
                    end repeat
                    return "\(noMatchText)"
                end tell
                """
        case .iTerm:
            return """
                tell application id "com.googlecode.iterm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is \(t) then
                                    -- w, t and s are positional references (window 2, …): read the
                                    -- ids now, then work inside the window addressed by its id, whose
                                    -- tabs keep their places when one is selected.
                                    set wid to id of w
                                    set sid to id of s
                                    tell window id wid
                                        repeat with t2 in tabs
                                            repeat with s2 in sessions of t2
                                                if id of s2 is sid then
                                                    tell s2 to select
                                                    tell t2 to select
                                                end if
                                            end repeat
                                        end repeat
                                        select
                                    end tell
                                    activate
                                    return
                                end if
                            end repeat
                        end repeat
                    end repeat
                    return "\(noMatchText)"
                end tell
                """
        case .terminal:
            return """
                tell application id "com.apple.Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is \(t) then
                                set selected tab of w to t
                                set index of w to 1
                                activate
                                return
                            end if
                        end repeat
                    end repeat
                    return "\(noMatchText)"
                end tell
                """
        }
    }

    public static func outcome(exitStatus: Int32, stdout: String, stderr: String) -> FocusOutcome {
        let output = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let error = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if error.contains("-1743") { return .permissionDenied }
        if error.contains("-1708") || error.lowercased().contains("scripting is disabled") { return .scriptingDisabled }
        if exitStatus == 0 && output.isEmpty { return .focused }
        if exitStatus == 0 && output == noMatchText { return .noMatch }
        return .failed(error.isEmpty ? "osascript exited \(exitStatus): \(output)" : error)
    }

    public static func permissionMessage(appName: String) -> String {
        "Allow Claude Monitor to control \(appName) in System Settings › Privacy & Security › Automation"
    }
}

/// Runs an AppleScript and returns its exit status, stdout and stderr.
public protocol ScriptRunner: Sendable {
    func run(_ script: String) -> (exitStatus: Int32, stdout: String, stderr: String)
}

/// Brings an app to the front without a script.
public protocol AppActivator: Sendable {
    func activate(_ app: TerminalApp)
}

/// `/usr/bin/osascript -e`, so a permission prompt never blocks the app's main thread.
public struct OsascriptRunner: ScriptRunner {
    public init() {}

    public func run(_ script: String) -> (exitStatus: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { return (-1, "", "could not run osascript: \(error.localizedDescription)") }
        // Read stderr alongside stdout, so a full stderr pipe can never block both processes.
        var stderr = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            stderr = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: stdout, as: UTF8.self), String(decoding: stderr, as: UTF8.self))
    }
}

/// `open -b <bundle id>` (or `open -a <path>`), which needs no Automation permission.
public struct OpenActivator: AppActivator {
    public init() {}

    public func activate(_ app: TerminalApp) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = app.bundleIdentifier.map { ["-b", $0] } ?? ["-a", app.bundlePath]
        try? process.run()
        process.waitUntilExit()
    }
}

/// Handles a row click: runs the focus script, falls back to activating the app, and keeps each row's
/// permission message until a later click on that row focuses it.
public final class FocusController: @unchecked Sendable {
    let runner: ScriptRunner
    let activator: AppActivator
    let lock = NSLock()
    var storedMessages: [Int32: String] = [:]

    public init(runner: ScriptRunner = OsascriptRunner(), activator: AppActivator = OpenActivator()) {
        self.runner = runner
        self.activator = activator
    }

    public var messages: [Int32: String] {
        lock.lock()
        defer { lock.unlock() }
        return storedMessages
    }

    /// Drops the messages of sessions that are no longer live, so a reused pid starts clean.
    public func keepMessages(for livePids: Set<Int32>) {
        lock.lock()
        storedMessages = storedMessages.filter { livePids.contains($0.key) }
        lock.unlock()
    }

    /// Call off the main thread. Returns nil, doing nothing, for a session with no terminal app.
    @discardableResult
    public func focus(pid: Int32, app: TerminalApp?, tty: String?) -> FocusOutcome? {
        guard let app else { return nil }
        guard let tty, let script = FocusScript.script(app: app, tty: tty) else {
            activator.activate(app)
            return .noMatch
        }
        let result = runner.run(script)
        let outcome = FocusScript.outcome(exitStatus: result.exitStatus, stdout: result.stdout, stderr: result.stderr)
        lock.lock()
        switch outcome {
        case .focused: storedMessages[pid] = nil
        case .permissionDenied: storedMessages[pid] = FocusScript.permissionMessage(appName: app.name)
        default: break
        }
        lock.unlock()
        switch outcome {
        case .noMatch, .scriptingDisabled, .failed: activator.activate(app)
        case .focused, .permissionDenied: break
        }
        return outcome
    }
}
