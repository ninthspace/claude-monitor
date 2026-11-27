import Foundation

/// The content of `~/.claude/monitor/sessions.json`: every live session with its state and tab title,
/// for other tools (the Stream Deck plugin) to read.
public struct SessionsFile: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var pid: Int32
        public var sessionId: String
        public var cwd: String
        /// The last component of `cwd`.
        public var folder: String
        /// `waiting`, `busy`, `idle`, or the session's raw status.
        public var state: String
        public var waitingFor: String?
        /// The terminal tab's title as `TabTitles` returns it, or nil when unknown.
        public var title: String?
        /// `title`, else `folder`.
        public var displayName: String
        /// The terminal app's name, or nil when the session's terminal is unknown.
        public var terminal: String?
        /// Running subagents, or nil when the hooks cannot report them.
        public var subagents: Int? = nil

        enum CodingKeys: String, CodingKey {
            case pid, sessionId, cwd, folder, state, waitingFor, title, displayName, terminal, subagents
        }

        // Optional fields are written as null rather than left out, so readers see every key.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(pid, forKey: .pid)
            try c.encode(sessionId, forKey: .sessionId)
            try c.encode(cwd, forKey: .cwd)
            try c.encode(folder, forKey: .folder)
            try c.encode(state, forKey: .state)
            try c.encode(waitingFor, forKey: .waitingFor)
            try c.encode(title, forKey: .title)
            try c.encode(displayName, forKey: .displayName)
            try c.encode(terminal, forKey: .terminal)
            try c.encode(subagents, forKey: .subagents)
        }
    }

    public static let fileName = "sessions.json"

    public var version: Int
    public var updatedAt: Date
    public var appPid: Int32
    public var sessions: [Entry]

    /// Builds the file's content from a sweep's snapshot and the tab titles by pid. Sessions are ordered
    /// alphabetically by display name ignoring case, then by pid.
    public static func encode(snapshot: Snapshot, titles: [Int32: String], appPid: Int32, now: Date) -> SessionsFile {
        let subagents = Dictionary(snapshot.rows.map { ($0.pid, $0.subagentCount) }, uniquingKeysWith: { a, _ in a })
        let entries = snapshot.sessions.map { session -> Entry in
            let folder = URL(fileURLWithPath: session.cwd).lastPathComponent
            let title = titles[session.pid]
            return Entry(
                pid: session.pid, sessionId: session.sessionId, cwd: session.cwd, folder: folder,
                state: session.status, waitingFor: session.waitingFor, title: title,
                displayName: title ?? folder, terminal: snapshot.terminals[session.pid]?.name,
                subagents: subagents[session.pid] ?? nil)
        }
        // Alphabetical by display name, ignoring case, then by pid; waiting sessions are not grouped first.
        let sorted = entries.sorted { a, b in
            let order = a.displayName.caseInsensitiveCompare(b.displayName)
            if order != .orderedSame { return order == .orderedAscending }
            return a.pid < b.pid
        }
        return SessionsFile(version: 1, updatedAt: now, appPid: appPid, sessions: sorted)
    }

    /// Writes `sessions.json` into `directory` by writing a temporary file and renaming it into place.
    /// Returns false, and leaves the file untouched, when the file on disk already holds the same content
    /// apart from `updatedAt`, or when the write fails.
    @discardableResult
    public static func write(_ file: SessionsFile, to directory: URL) -> Bool {
        let url = directory.appendingPathComponent(fileName)
        if let data = try? Data(contentsOf: url), let existing = try? decoder.decode(SessionsFile.self, from: data) {
            var comparable = existing
            comparable.updatedAt = file.updatedAt
            if comparable == file { return false }
        }
        guard let data = try? encoder.encode(file) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
