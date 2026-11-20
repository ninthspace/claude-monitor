import Darwin
import Foundation

/// What the monitor needs to know about one running process.
public struct ProcessInfoEntry: Sendable, Equatable {
    public var startTime: Date
    /// The basename of argv[0] (what `ps -o comm` shows); the kernel's `p_comm` when argv cannot be read.
    public var comm: String
    /// The controlling terminal's device number, nil when the process has none.
    public var ttyDevice: Int32?
    public var parentPid: Int32
    public var executablePath: String?

    public init(startTime: Date, comm: String, ttyDevice: Int32?, parentPid: Int32, executablePath: String?) {
        self.startTime = startTime
        self.comm = comm
        self.ttyDevice = ttyDevice
        self.parentPid = parentPid
        self.executablePath = executablePath
    }
}

public protocol ProcessTable {
    /// The running process with this pid, or nil when there is none.
    func process(_ pid: Int32) -> ProcessInfoEntry?
}

/// Reads processes from the kernel with `sysctl` and `proc_pidpath`.
public struct SystemProcessTable: ProcessTable {
    public init() {}

    public func process(_ pid: Int32) -> ProcessInfoEntry? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        // A zombie has exited; it is not a running session.
        if info.kp_proc.p_stat == SZOMB { return nil }
        let started = info.kp_proc.p_starttime
        let startTime = Date(timeIntervalSince1970: Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
        let tdev = info.kp_eproc.e_tdev
        return ProcessInfoEntry(
            startTime: startTime,
            comm: Self.argv0Basename(pid) ?? Self.kernelComm(info),
            ttyDevice: tdev == -1 ? nil : tdev,
            parentPid: info.kp_eproc.e_ppid,
            executablePath: Self.executablePath(pid)
        )
    }

    static func kernelComm(_ info: kinfo_proc) -> String {
        var comm = info.kp_proc.p_comm
        return withUnsafeBytes(of: &comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// argv[0]'s basename from `KERN_PROCARGS2`: an argc, the executable path, NUL padding, then argv.
    static func argv0Basename(_ pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }  // executable path
        while index < size, buffer[index] == 0 { index += 1 }  // padding
        let start = index
        while index < size, buffer[index] != 0 { index += 1 }
        guard index > start else { return nil }
        let argv0 = String(decoding: buffer[start..<index], as: UTF8.self)
        let base = (argv0 as NSString).lastPathComponent
        return base.isEmpty ? nil : base
    }
}
