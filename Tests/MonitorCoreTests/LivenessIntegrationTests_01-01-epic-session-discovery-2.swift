// Independent tests: 01-01-epic-session-discovery Story 2
// "Liveness by pid and process start time" — integration criteria (real processes).
// Boundaries: SystemProcessTable() conforming to ProcessTable
//   (process(_ pid: Int32) -> ProcessInfoEntry?, with startTime, comm, parentPid);
//   the built executable `claude-monitor debug-live <dir>`, which decodes <dir>, runs Liveness
//   with SystemProcessTable and TimeZone.current, and prints each live session's pid on its own
//   line to stdout.
// Each test spawns `/bin/sleep 30` and kills it afterwards. The child's real start time is read
// here with sysctl(KERN_PROC_PID), independent of SystemProcessTable.

import Foundation
import Testing

@testable import MonitorCore

private enum S0101Story2Integration {
    /// The executable built beside the test bundle (probed in Story 1).
    static var executable: URL {
        Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent("claude-monitor")
    }

    static func spawnSleep() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        return process
    }

    static func stop(_ process: Process) {
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()
    }

    /// `kp_proc.p_starttime` of `pid`, or nil when no such process exists.
    static func kernelStartTime(_ pid: Int32) -> Date? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    /// `date` in the C locale's `%c` form in `zone`: `Thu Nov  5 09:00:00 2026`, the day padded
    /// to width 2 with a space.
    static func cLocaleC(_ date: Date, in zone: TimeZone) -> String {
        func formatter(_ format: String) -> DateFormatter {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = zone
            f.dateFormat = format
            return f
        }
        let head = formatter("EEE MMM").string(from: date)
        let day = formatter("d").string(from: date)
        let tail = formatter("HH:mm:ss yyyy").string(from: date)
        let paddedDay = day.count == 1 ? " " + day : day
        return "\(head) \(paddedDay) \(tail)"
    }

    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-01-01-2-int-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func writeSession(
        pid: Int32, procStart: String, startedAt: Date, in dir: URL
    ) throws {
        let object: [String: Any] = [
            "pid": Int(pid),
            "sessionId": "00000000-0000-4000-8000-\(UUID().uuidString.suffix(12).lowercased())",
            "cwd": "/Users/user/Work/git/project-a",
            "startedAt": Int64((startedAt.timeIntervalSince1970 * 1000).rounded()),
            "procStart": procStart,
            "kind": "interactive",
            "name": "session-\(pid)",
            "status": "idle",
            "statusUpdatedAt": Int64((startedAt.timeIntervalSince1970 * 1000).rounded()),
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try data.write(to: dir.appendingPathComponent("\(pid).json"))
    }

    /// Runs the built executable with `arguments` and `environment`, returning its stdout and
    /// exit status. The run is killed after 20 s.
    static func run(arguments: [String], environment: [String: String]) throws -> (
        stdout: String, status: Int32
    ) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(20)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return (String(decoding: data, as: UTF8.self), process.terminationStatus)
    }
}

@Suite("01-01 Story 2: liveness against real processes", .serialized)
struct LivenessStory2IntegrationTests {
    fileprivate typealias H = S0101Story2Integration

    // MARK: Criterion 6

    @Test("SystemProcessTable returns a spawned child's start time, comm and parent pid; absent after exit")
    func systemProcessTableReadsChild() throws {
        let spawnedAt = Date()
        let child = try H.spawnSleep()
        defer { H.stop(child) }
        let pid = child.processIdentifier

        let table = SystemProcessTable()
        let entry = try #require(table.process(pid))
        #expect(abs(entry.startTime.timeIntervalSince(spawnedAt)) < 1)
        #expect(entry.comm == "sleep")
        #expect(entry.parentPid == getpid())

        H.stop(child)
        var absent = table.process(pid) == nil
        let deadline = Date().addingTimeInterval(2)
        while !absent && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            absent = table.process(pid) == nil
        }
        #expect(absent)
    }

    // MARK: Criterion 7

    @Test("debug-live under LANG=en_GB.UTF-8 and TZ=America/New_York prints a session whose procStart is in New York %c form")
    func debugLiveUnderOtherLocaleAndZone() throws {
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let dir = try H.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let child = try H.spawnSleep()
        defer { H.stop(child) }
        let livePid = child.processIdentifier
        let start = try #require(H.kernelStartTime(livePid))
        try H.writeSession(
            pid: livePid, procStart: H.cLocaleC(start, in: newYork),
            startedAt: start.addingTimeInterval(1), in: dir)

        // Control: a session whose process has exited is not printed.
        let gone = try H.spawnSleep()
        let gonePid = gone.processIdentifier
        let goneStart = try #require(H.kernelStartTime(gonePid))
        H.stop(gone)
        try H.writeSession(
            pid: gonePid, procStart: H.cLocaleC(goneStart, in: newYork),
            startedAt: goneStart.addingTimeInterval(1), in: dir)

        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "LC_ALL")
        environment.removeValue(forKey: "LC_TIME")
        environment["LANG"] = "en_GB.UTF-8"
        environment["TZ"] = "America/New_York"

        let result = try H.run(arguments: ["debug-live", dir.path], environment: environment)
        let printed = result.stdout.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        #expect(printed == [String(livePid)])
    }
}
