import Foundation

/// Whether one store entry counts as a running subagent, and why not when it does not.
public struct EntryDecision: Sendable, Equatable {
    public var name: String
    /// nil when the entry is counted.
    public var reason: String?
}

/// Counts running subagents per session from the store the hook writes. Reads entry files (a short
/// transcript path each) and stats transcripts; never opens a transcript and never deletes an entry.
public enum SubagentCounter {
    /// An entry with no transcript activity for this long is a subagent killed without a Stop.
    public static let staleAfter: TimeInterval = 30 * 60
    /// A stopped entry still counts while its transcript changed after the stop and this recently.
    public static let continuedWithin: TimeInterval = 10
    /// A session directory whose session is gone is deleted once untouched for this long.
    public static let orphanAfter: TimeInterval = 10 * 60

    public static func counts(
        store: URL, live: [Session], startTimes: [Int32: Date], installed: Bool, installedAt: Date?,
        now: Date, stat: (URL) -> Date?
    ) -> [String: SubagentCount] {
        var result: [String: SubagentCount] = [:]
        for session in live {
            result[session.sessionId] = count(
                session, store: store, startTimes: startTimes, installed: installed, installedAt: installedAt,
                now: now, stat: stat)
        }
        return result
    }

    static func count(
        _ session: Session, store: URL, startTimes: [Int32: Date], installed: Bool, installedAt: Date?,
        now: Date, stat: (URL) -> Date?
    ) -> SubagentCount {
        guard installed else { return .unknown }
        let directory = store.appendingPathComponent(session.sessionId, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue
        else {
            // A session already running when the hooks were installed may never fire them.
            if let installedAt, let started = startTimes[session.pid], started < installedAt { return .unknown }
            return .count(0)
        }
        return .count(decide(directory: directory, now: now, stat: stat).filter { $0.reason == nil }.count)
    }

    /// Every entry of every live session's directory, counted or excluded with a reason.
    public static func classify(
        store: URL, live: [Session], startTimes: [Int32: Date], installed: Bool, installedAt: Date?,
        now: Date, stat: (URL) -> Date?
    ) -> [String: [EntryDecision]] {
        var result: [String: [EntryDecision]] = [:]
        for session in live {
            let directory = store.appendingPathComponent(session.sessionId, isDirectory: true)
            result[session.sessionId] = decide(directory: directory, now: now, stat: stat)
        }
        return result
    }

    static func decide(directory: URL, now: Date, stat: (URL) -> Date?) -> [EntryDecision] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        return names.map { name in
            EntryDecision(name: name, reason: exclusion(name: name, directory: directory, now: now, stat: stat))
        }
    }

    /// nil when the entry counts as a running subagent.
    static func exclusion(name: String, directory: URL, now: Date, stat: (URL) -> Date?) -> String? {
        if name.hasPrefix(HookHandler.tempPrefix) { return "temp file" }
        // Agent ids have no dots, so any other dot file (the background-task record) is not an entry.
        if name.hasPrefix(".") { return "not an entry" }
        let entry = directory.appendingPathComponent(name)
        guard let entryTime = stat(entry) else { return "unreadable entry" }
        let transcriptTime = transcriptPath(entry).flatMap { stat(URL(fileURLWithPath: $0)) }
        if name.hasSuffix(HookHandler.stoppedSuffix) {
            // The entry's modification time is its stop time.
            guard let transcriptTime, transcriptTime > entryTime else { return "stopped" }
            return now.timeIntervalSince(transcriptTime) <= continuedWithin ? nil : "stopped"
        }
        if now.timeIntervalSince(entryTime) <= staleAfter { return nil }
        if let transcriptTime, now.timeIntervalSince(transcriptTime) <= staleAfter { return nil }
        return "stale: no activity for 30 minutes"
    }

    /// The transcript path an entry holds; reads at most 4 KB of the entry, never the transcript.
    static func transcriptPath(_ entry: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: entry) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096) else { return nil }
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    /// The modification time of a file on disk, nil when it cannot be read.
    public static func fileModificationTime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Deletes session directories untouched for over 10 minutes whose session is not live.
    public static func cleanup(store: URL, live: [Session], now: Date) {
        let liveIds = Set(live.map(\.sessionId))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? []
        for name in names where !liveIds.contains(name) {
            let directory = store.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                isDirectory.boolValue, let touched = fileModificationTime(directory),
                now.timeIntervalSince(touched) > orphanAfter
            else { continue }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The descriptions of a session's running background tasks, from the record `Stop` writes.
    public static func backgroundTasks(store: URL, sessionId: String) -> [String] {
        let record = store.appendingPathComponent(sessionId).appendingPathComponent(HookHandler.backgroundName)
        guard let data = try? Data(contentsOf: record),
            let tasks = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]]
        else { return [] }
        return tasks.map { $0["description"] ?? $0["command"] ?? "background task" }
    }

    /// When the session's last turn ended with a question, from the marker `Stop` writes; nil when it did not.
    public static func questionAskedAt(store: URL, sessionId: String) -> Date? {
        fileModificationTime(store.appendingPathComponent(sessionId).appendingPathComponent(HookHandler.questionName))
    }
}

/// Idle sessions whose last reply asked a question are shown as waiting.
public enum Questions {
    /// How much earlier than the session's last state change the question may have been recorded and still count.
    /// `Stop` runs as the turn ends, so the session turns idle at about the same time.
    public static let tolerance: TimeInterval = 10

    /// The sessions with each idle one whose question is current turned to `waiting`, `waitingFor` "question".
    /// A question older than the session's last state change (an interrupted later turn) does not count.
    public static func apply(_ sessions: [Session], askedAt: (Session) -> Date?) -> [Session] {
        sessions.map { session in
            guard session.status == "idle", let asked = askedAt(session) else { return session }
            if let changed = session.statusUpdatedAt, asked < changed.addingTimeInterval(-tolerance) { return session }
            var shown = session
            shown.status = "waiting"
            shown.waitingFor = "question"
            return shown
        }
    }
}
