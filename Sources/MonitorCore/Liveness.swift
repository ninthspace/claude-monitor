import Foundation

public enum Liveness {
    /// How far a process's start may be from the instant in `procStart` (which is truncated to the second).
    static let startTolerance: TimeInterval = 1
    /// How long before `startedAt` the process may have started, for the fallback check.
    static let startedAtWindow: TimeInterval = 30

    /// The decoded sessions whose process is running, plus the previous sweep's session for any pid whose
    /// file failed to decode this sweep while its process still runs.
    public static func live(
        decoded: DecodeResult, processes: ProcessTable, previous: [Session], timeZone: TimeZone
    ) -> [Session] {
        var result = decoded.sessions.filter { isLive($0, processes: processes, timeZone: timeZone) }
        let previousByPid = Dictionary(previous.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        for pid in decoded.failures.keys.sorted() {
            guard let earlier = previousByPid[pid], isLive(earlier, processes: processes, timeZone: timeZone) else {
                continue
            }
            result.append(earlier)
        }
        return result
    }

    /// A session is live when its pid runs and that process started at `procStart`, or, failing that
    /// (no `procStart`, an unparseable one, or a mismatch after a time-zone change), when the process is
    /// `claude` and started within 30 s before `startedAt`.
    public static func isLive(_ session: Session, processes: ProcessTable, timeZone: TimeZone) -> Bool {
        guard let process = processes.process(session.pid) else { return false }
        if let text = session.procStart, let started = parseProcStart(text, timeZone: timeZone),
            abs(process.startTime.timeIntervalSince(started)) <= startTolerance
        {
            return true
        }
        guard process.comm == "claude", let startedAt = session.startedAt else { return false }
        let lead = startedAt.timeIntervalSince(process.startTime)
        return lead >= -startTolerance && lead <= startedAtWindow
    }

    /// Parses `procStart`, written in the C locale's `%c` form in local time (`Thu Nov  5 09:00:00 2026`).
    public static func parseProcStart(_ text: String, timeZone: TimeZone) -> Date? {
        let collapsed = text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: collapsed)
    }
}
