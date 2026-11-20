import Darwin
import Foundation

/// The terminal app a session runs in.
public struct TerminalApp: Sendable, Equatable, Hashable {
    /// The `.app` bundle's path.
    public var bundlePath: String
    public var name: String
    public var bundleIdentifier: String?

    public init(bundlePath: String, name: String, bundleIdentifier: String?) {
        self.bundlePath = bundlePath
        self.name = name
        self.bundleIdentifier = bundleIdentifier
    }
}

public enum TerminalLocator {
    /// The session process's controlling tty (`/dev/ttysNNN`, nil when it has none) and the terminal app:
    /// the most distant ancestor whose executable lies inside a `.app` bundle, resolved to the outermost
    /// bundle in that path (`Code.app/…/Code Helper.app` gives `Code.app`).
    public static func locate(pid: Int32, processes: ProcessTable) -> (tty: String?, app: TerminalApp?) {
        guard let process = processes.process(pid) else { return (nil, nil) }
        let tty = process.ttyDevice.flatMap(ttyPath)
        var app: TerminalApp?
        var current: Int32? = process.parentPid
        var seen: Set<Int32> = [pid]
        while let ancestor = current, ancestor > 1, !seen.contains(ancestor), let entry = processes.process(ancestor) {
            seen.insert(ancestor)
            if let path = entry.executablePath, let found = terminalApp(executablePath: path) { app = found }
            current = entry.parentPid
        }
        return (tty, app)
    }

    public static func ttyPath(_ device: Int32) -> String? {
        guard device != -1, let name = devname(device, S_IFCHR) else { return nil }
        let text = String(cString: name)
        return text.isEmpty || text == "??" ? nil : "/dev/" + text
    }

    /// The outermost `.app` bundle containing an executable path, nil when there is none.
    public static func terminalApp(executablePath path: String) -> TerminalApp? {
        guard let range = path.range(of: ".app/") else { return nil }
        let bundlePath = String(path[..<range.lowerBound]) + ".app"
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = cache[bundlePath] { return cached }
        let fileName = (bundlePath as NSString).lastPathComponent
        let bundle = Bundle(path: bundlePath)
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? String(fileName.dropLast(".app".count))
        let app = TerminalApp(bundlePath: bundlePath, name: name, bundleIdentifier: bundle?.bundleIdentifier)
        cache[bundlePath] = app
        return app
    }

    /// Bundle lookups read Info.plist from disk; the result for a path does not change while the app runs.
    nonisolated(unsafe) static var cache: [String: TerminalApp] = [:]
    static let cacheLock = NSLock()
}
