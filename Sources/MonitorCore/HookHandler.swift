import Foundation

/// What one hook payload did to the subagent store.
public enum HookOutcome: Sendable, Equatable {
    case created
    case replaced
    case stopped
    case removedSession
    /// A turn ended; the session's running background tasks were recorded (their number).
    case background(Int)
    case ignored(String)
}

/// Applies `SubagentStart`, `SubagentStop`, `SessionEnd` and `Stop` hook payloads to the subagent store:
/// `<store>/<session_id>/<agent_id>` holds the agent's transcript path while it runs and becomes
/// `<agent_id>.stopped`, modified at the stop time, when it stops.
public enum HookHandler {
    public static let stoppedSuffix = ".stopped"
    public static let tempPrefix = ".tmp-"
    /// The session's running background tasks, as a JSON array; absent when there are none.
    public static let backgroundName = ".background"
    /// Present when the session's last turn ended with a reply whose last character is `?`; modified at that turn's end.
    public static let questionName = ".question"

    public static func handle(stdin: Data, store: URL, now: Date) -> HookOutcome {
        guard let payload = (try? JSONSerialization.jsonObject(with: stdin)) as? [String: Any] else {
            return .ignored("malformed")
        }
        guard let event = payload["hook_event_name"] as? String else { return .ignored("no event") }
        switch event {
        case "SubagentStart": return start(payload, store: store)
        case "SubagentStop": return stop(payload, store: store, now: now)
        case "SessionEnd": return end(payload, store: store)
        case "Stop": return background(payload, store: store, now: now)
        default: return .ignored("unknown event \(event)")
        }
    }

    static let idCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

    /// A store path component: 1–128 letters, digits, `-` or `_`. Anything else (`/`, `..`, NUL, a
    /// `.stopped` or `.tmp-` suffix) could reach outside the session directory or mimic a store name.
    static func validID(_ value: Any?) -> String? {
        guard let id = value as? String, !id.isEmpty, id.unicodeScalars.count <= 128,
            id.unicodeScalars.allSatisfy({ idCharacters.contains($0) })
        else { return nil }
        return id
    }

    static func start(_ payload: [String: Any], store: URL) -> HookOutcome {
        guard let session = validID(payload["session_id"]) else { return .ignored("bad session_id") }
        guard let agent = validID(payload["agent_id"]) else { return .ignored("bad agent_id") }
        guard let type = payload["agent_type"] as? String, !type.isEmpty else { return .ignored("internal agent") }
        let transcript = (payload["transcript_path"] as? String).map { mainTranscript in
            ((mainTranscript as NSString).deletingLastPathComponent as NSString)
                .appendingPathComponent("\(session)/subagents/agent-\(agent).jsonl")
        } ?? ""
        let fm = FileManager.default
        let directory = store.appendingPathComponent(session, isDirectory: true)
        let entry = directory.appendingPathComponent(agent)
        let temp = directory.appendingPathComponent(
            "\(tempPrefix)\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let existed = fm.fileExists(atPath: entry.path)
            try Data(transcript.utf8).write(to: temp)
            guard rename(temp.path, entry.path) == 0 else {
                try? fm.removeItem(at: temp)
                return .ignored("write failed")
            }
            // A resumed agent: its earlier stop no longer applies.
            try? fm.removeItem(at: directory.appendingPathComponent(agent + stoppedSuffix))
            return existed ? .replaced : .created
        } catch {
            try? fm.removeItem(at: temp)
            return .ignored("write failed")
        }
    }

    static func stop(_ payload: [String: Any], store: URL, now: Date) -> HookOutcome {
        guard let session = validID(payload["session_id"]) else { return .ignored("bad session_id") }
        guard let agent = validID(payload["agent_id"]) else { return .ignored("bad agent_id") }
        let directory = store.appendingPathComponent(session, isDirectory: true)
        let entry = directory.appendingPathComponent(agent)
        let stopped = directory.appendingPathComponent(agent + stoppedSuffix)
        guard rename(entry.path, stopped.path) == 0 else {
            return errno == ENOENT ? .ignored("no entry") : .ignored("write failed")
        }
        // rename keeps the Start time; the stop time is what the counter reads.
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: stopped.path)
        return .stopped
    }

    /// A turn's `Stop` lists the session's background tasks: record the running shells, or remove the record.
    /// It also records whether the turn's last reply ends with a question.
    static func background(_ payload: [String: Any], store: URL, now: Date) -> HookOutcome {
        guard let session = validID(payload["session_id"]) else { return .ignored("bad session_id") }
        recordQuestion(payload["last_assistant_message"] as? String, directory: store.appendingPathComponent(session, isDirectory: true), now: now)
        guard let tasks = payload["background_tasks"] as? [Any] else { return .ignored("no background_tasks") }
        let running: [[String: String]] = tasks.compactMap { item in
            guard let task = item as? [String: Any] else { return nil }
            if let status = task["status"] as? String, status != "running" { return nil }
            // Shells only: a background subagent is already counted by the subagent hooks.
            if let type = task["type"] as? String, type != "shell" { return nil }
            var kept: [String: String] = [:]
            for key in ["type", "description", "command"] {
                if let value = task[key] as? String { kept[key] = value }
            }
            return kept
        }
        let fm = FileManager.default
        let directory = store.appendingPathComponent(session, isDirectory: true)
        let record = directory.appendingPathComponent(backgroundName)
        if running.isEmpty {
            try? fm.removeItem(at: record)
            return .background(0)
        }
        let temp = directory.appendingPathComponent(
            "\(tempPrefix)\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: running, options: [.sortedKeys]).write(to: temp)
            guard rename(temp.path, record.path) == 0 else {
                try? fm.removeItem(at: temp)
                return .ignored("write failed")
            }
            return .background(running.count)
        } catch {
            try? fm.removeItem(at: temp)
            return .ignored("write failed")
        }
    }

    /// Whether a reply ends with a question: its last character, after whitespace and trailing Markdown
    /// emphasis or code marks, is `?`.
    public static func endsWithQuestion(_ message: String) -> Bool {
        let trimmed = message.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "*_`")))
        return trimmed.hasSuffix("?")
    }

    /// Writes the question marker, modified at `now`, when the reply ends with a question, and removes it otherwise.
    static func recordQuestion(_ message: String?, directory: URL, now: Date) {
        let fm = FileManager.default
        let marker = directory.appendingPathComponent(questionName)
        guard let message, endsWithQuestion(message) else {
            try? fm.removeItem(at: marker)
            return
        }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard fm.createFile(atPath: marker.path, contents: Data()) else { return }
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: marker.path)
    }

    static func end(_ payload: [String: Any], store: URL) -> HookOutcome {
        guard let session = validID(payload["session_id"]) else { return .ignored("bad session_id") }
        let directory = store.appendingPathComponent(session, isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return .ignored("no session directory") }
        do {
            try FileManager.default.removeItem(at: directory)
            return .removedSession
        } catch {
            return .ignored("write failed")
        }
    }
}
