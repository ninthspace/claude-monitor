import Foundation

/// One Claude Code session as described by its `~/.claude/sessions/<pid>.json` file.
public struct Session: Sendable, Equatable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String
    public var status: String
    public var name: String?
    public var kind: String?
    public var waitingFor: String?
    public var procStart: String?
    public var startedAt: Date?
    public var statusUpdatedAt: Date?

    public init(
        pid: Int32, sessionId: String, cwd: String, status: String,
        name: String? = nil, kind: String? = nil, waitingFor: String? = nil,
        procStart: String? = nil, startedAt: Date? = nil, statusUpdatedAt: Date? = nil
    ) {
        self.pid = pid
        self.sessionId = sessionId
        self.cwd = cwd
        self.status = status
        self.name = name
        self.kind = kind
        self.waitingFor = waitingFor
        self.procStart = procStart
        self.startedAt = startedAt
        self.statusUpdatedAt = statusUpdatedAt
    }
}

/// The result of reading a sessions directory: every `*.json` file is either a session or a failure.
public struct DecodeResult: Sendable, Equatable {
    public var sessions: [Session]
    /// Pid (from the file name) → why the file was not read.
    public var failures: [Int32: String]

    public init(sessions: [Session] = [], failures: [Int32: String] = [:]) {
        self.sessions = sessions
        self.failures = failures
    }
}

public enum SessionDecoder {
    /// Reads every `<pid>.json` file in `directory`. Unknown keys are ignored, an optional key that is
    /// missing or of the wrong type is nil, and a file that cannot be read is reported in `failures`.
    public static func decode(directory: URL) -> DecodeResult {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var result = DecodeResult()
        for name in names {
            guard let filePid = canonicalPid(fileName: name) else { continue }
            switch decodeFile(directory.appendingPathComponent(name), pid: filePid) {
            case .success(let session): result.sessions.append(session)
            case .failure(let reason): result.failures[filePid] = reason.text
            }
        }
        return result
    }

    /// The pid of a session file named exactly `<pid>.json` (decimal digits, no sign or leading zero).
    /// Any other name is not a session file and is skipped.
    public static func canonicalPid(fileName name: String) -> Int32? {
        guard name.hasSuffix(".json") else { return nil }
        let stem = String(name.dropLast(".json".count))
        guard let pid = Int32(stem), pid > 0, String(pid) == stem else { return nil }
        return pid
    }

    struct Reason: Error { let text: String }

    static func decodeFile(_ url: URL, pid filePid: Int32) -> Result<Session, Reason> {
        guard let data = try? Data(contentsOf: url) else { return .failure(Reason(text: "unreadable")) }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(Reason(text: "not a JSON object"))
        }
        guard let pidNumber = object["pid"] as? NSNumber, !isBool(pidNumber) else {
            return .failure(Reason(text: "missing pid"))
        }
        guard pidNumber.int64Value == Int64(filePid) else { return .failure(Reason(text: "pid mismatch")) }
        guard let sessionId = object["sessionId"] as? String else { return .failure(Reason(text: "missing sessionId")) }
        guard let cwd = object["cwd"] as? String else { return .failure(Reason(text: "missing cwd")) }
        guard let status = object["status"] as? String else { return .failure(Reason(text: "missing status")) }
        return .success(Session(
            pid: filePid, sessionId: sessionId, cwd: cwd, status: status,
            name: object["name"] as? String,
            kind: object["kind"] as? String,
            waitingFor: object["waitingFor"] as? String,
            procStart: object["procStart"] as? String,
            startedAt: millis(object["startedAt"]),
            statusUpdatedAt: millis(object["statusUpdatedAt"])
        ))
    }

    static func millis(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber, !isBool(number) else { return nil }
        return Date(timeIntervalSince1970: number.doubleValue / 1000)
    }

    static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
