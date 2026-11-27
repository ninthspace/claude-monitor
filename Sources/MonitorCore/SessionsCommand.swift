import Darwin
import Foundation

/// `claude-monitor sessions --json`: prints `sessions.json` with `appRunning` added.
public enum SessionsCommand {
    static let noFile = #"{"appRunning":false,"sessions":[],"version":1}"#

    /// The output and exit status. A missing file prints an empty list; a file that does not parse prints the
    /// same with an `error`. `appRunning` is whether the file's `appPid` is the running app, as `isApp` says.
    public static func render(stateFile: URL, isApp: (Int32) -> Bool) -> (output: String, status: Int32) {
        guard let data = try? Data(contentsOf: stateFile) else { return (noFile, 0) }
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (json(["version": 1, "sessions": [], "appRunning": false, "error": "sessions.json does not parse"]), 0)
        }
        let appPid = (object["appPid"] as? NSNumber)?.int32Value
        object["appRunning"] = appPid.map(isApp) ?? false
        return (json(object), 0)
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return noFile }
        return text
    }
}

/// Whether a pid is the running Claude Monitor app. The app and the CLI are the same binary, so a check by
/// process name would match the CLI itself; this compares the process's executable and excludes `ownPid`.
public enum AppCheck {
    /// `executable` is the app's executable; by default this process's own, which the app shares.
    public static func isApp(pid: Int32, ownPid: Int32, executable: String) -> Bool {
        guard pid > 0, pid != ownPid, kill(pid, 0) == 0 || errno == EPERM,
              let path = executablePath(of: pid)
        else { return false }
        return resolved(path) == resolved(executable)
    }

    public static func isApp(pid: Int32, ownPid: Int32) -> Bool {
        guard let own = executablePath(of: getpid()) else { return false }
        return isApp(pid: pid, ownPid: ownPid, executable: own)
    }

    static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
