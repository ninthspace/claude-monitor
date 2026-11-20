import Foundation

/// Why the settings file was left alone.
public enum SettingsHooksError: Error, CustomStringConvertible, LocalizedError {
    case invalid(String)
    case changedDuringWrite(String)
    case writeFailed(String)

    public var description: String {
        switch self {
        case .invalid(let message), .changedDuringWrite(let message), .writeFailed(let message): return message
        }
    }

    public var errorDescription: String? { description }
}

/// Adds and removes Claude Monitor's `SubagentStart`, `SubagentStop` and `SessionEnd` hooks in a Claude
/// Code settings file, leaving every other key and hook as it was.
public enum SettingsHooks {
    public static let events = ["SubagentStart", "SubagentStop", "SessionEnd"]
    /// The events `install-hooks` registers: `events` plus `Stop`, whose payload lists background tasks.
    public static let allEvents = events + ["Stop"]
    public static let markerName = "hooks-installed-at"
    static let maxAttempts = 3

    /// The command Claude Code runs: does nothing, successfully, when the binary is missing.
    public static func hookCommand(binary: String) -> String {
        "[ -x \"\(binary)\" ] && \"\(binary)\" hook; exit 0"
    }

    /// Whether a hook command is Claude Monitor's, whatever path it names.
    public static func isMonitorCommand(_ command: String) -> Bool {
        command.contains("claude-monitor\" hook") || command.contains("claude-monitor hook")
    }

    /// True when both `SubagentStart` and `SubagentStop` hold a Claude Monitor command.
    public static func installed(settings: URL) -> Bool {
        guard let data = try? Data(contentsOf: settings.resolvingSymlinksInPath()),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let hooks = root["hooks"] as? [String: Any]
        else { return false }
        return ["SubagentStart", "SubagentStop"].allSatisfy { event in
            ((hooks[event] as? [Any]) ?? []).contains { group in
                commands(in: group).contains(where: isMonitorCommand)
            }
        }
    }

    /// Merges one hook group per event (by default the three subagent events) into the settings file. Returns false when nothing needed to change.
    @discardableResult
    public static func install(
        settings: URL, command: String, monitorDir: URL, events: [String] = events, beforeReplace: () -> Void = {}
    ) throws -> Bool {
        let wrote = try rewrite(settings: settings, events: events, beforeReplace: beforeReplace) { root in
            var hooks = (root["hooks"] as? [String: Any]) ?? [:]
            for event in events {
                var groups = removingMonitorCommands(from: (hooks[event] as? [Any]) ?? [])
                groups.append(["hooks": [["type": "command", "command": command]]])
                hooks[event] = groups
            }
            root["hooks"] = hooks
        }
        try writeMarkerIfAbsent(monitorDir: monitorDir)
        return wrote
    }

    /// Removes every Claude Monitor command, and the groups and event keys that leaves empty.
    @discardableResult
    public static func uninstall(settings: URL, monitorDir: URL, events: [String] = events) throws -> Bool {
        let wrote = try rewrite(settings: settings, events: events, beforeReplace: {}, createIfMissing: false) { root in
            guard var hooks = root["hooks"] as? [String: Any] else { return }
            for event in events {
                guard let original = hooks[event] as? [Any] else { continue }
                let groups = removingMonitorCommands(from: original)
                if groups.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = groups }
            }
            if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }
        }
        try? FileManager.default.removeItem(at: monitorDir.appendingPathComponent(markerName))
        return wrote
    }

    // MARK: - Reading and writing

    static func rewrite(
        settings: URL, events: [String], beforeReplace: () -> Void, createIfMissing: Bool = true,
        change: (inout [String: Any]) -> Void
    ) throws -> Bool {
        let target = settings.resolvingSymlinksInPath()
        let fm = FileManager.default
        if isSymlink(target) {
            throw SettingsHooksError.invalid(
                "\(settings.path) is a symbolic link to a file that does not exist; it was left unchanged")
        }
        for _ in 0..<maxAttempts {
            let original = try read(target)
            if original == nil && !createIfMissing { return false }
            let root = try parse(original, path: target.path, events: events)
            var merged = root
            change(&merged)
            if NSDictionary(dictionary: merged).isEqual(to: root) && original != nil { return false }
            let output = try encode(merged)
            beforeReplace()
            let current = try read(target)
            guard current == original else { continue }
            let mode = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                throw SettingsHooksError.writeFailed(
                    "could not create \(target.deletingLastPathComponent().path): \(error.localizedDescription)")
            }
            if let original {
                let backup = target.deletingLastPathComponent().appendingPathComponent(
                    target.lastPathComponent + ".claude-monitor-backup-" + timestamp())
                do {
                    try original.write(to: backup, options: .withoutOverwriting)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                } catch {
                    throw SettingsHooksError.writeFailed(
                        "could not write the backup \(backup.path): \(error.localizedDescription); settings left unchanged")
                }
            }
            do {
                try output.write(to: target, options: .atomic)
                try fm.setAttributes([.posixPermissions: mode ?? NSNumber(value: 0o600)], ofItemAtPath: target.path)
            } catch {
                throw SettingsHooksError.writeFailed("could not write \(target.path): \(error.localizedDescription)")
            }
            return true
        }
        throw SettingsHooksError.changedDuringWrite(
            "\(target.path) changed during each of \(maxAttempts) attempts to update it; it was left as it is")
    }

    /// The file's bytes, nil when it does not exist.
    static func read(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw SettingsHooksError.invalid("could not read \(url.path): \(error.localizedDescription)")
        }
    }

    /// True for a symbolic link, which after resolving means one whose destination is missing.
    static func isSymlink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    static func parse(_ data: Data?, path: String, events: [String] = events) throws -> [String: Any] {
        guard let data else { return [:] }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SettingsHooksError.invalid("\(path) is not valid JSON (comments are not allowed); it was left unchanged")
        }
        guard let root = object as? [String: Any] else {
            throw SettingsHooksError.invalid("\(path) is not a JSON object; it was left unchanged")
        }
        guard let rawHooks = root["hooks"] else { return root }
        guard let hooks = rawHooks as? [String: Any] else {
            throw SettingsHooksError.invalid("\"hooks\" in \(path) is not an object; it was left unchanged")
        }
        for event in events {
            guard let value = hooks[event] else { continue }
            guard let groups = value as? [Any] else {
                throw SettingsHooksError.invalid("\"hooks.\(event)\" in \(path) is not an array; it was left unchanged")
            }
            for group in groups {
                guard let group = group as? [String: Any], group["hooks"] == nil || group["hooks"] is [Any] else {
                    throw SettingsHooksError.invalid(
                        "a group in \"hooks.\(event)\" in \(path) is not an object with a \"hooks\" array; it was left unchanged")
                }
            }
        }
        return root
    }

    static func encode(_ root: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }

    static func commands(in group: Any) -> [String] {
        guard let group = group as? [String: Any], let hooks = group["hooks"] as? [Any] else { return [] }
        return hooks.compactMap { ($0 as? [String: Any])?["command"] as? String }
    }

    /// The groups with Claude Monitor's commands taken out; a group this leaves empty is dropped.
    static func removingMonitorCommands(from groups: [Any]) -> [Any] {
        groups.compactMap { item -> Any? in
            guard var group = item as? [String: Any], let hooks = group["hooks"] as? [Any] else { return item }
            let kept = hooks.filter { hook in
                !(((hook as? [String: Any])?["command"] as? String).map(isMonitorCommand) ?? false)
            }
            if kept.count == hooks.count { return item }
            if kept.isEmpty { return nil }
            group["hooks"] = kept
            return group
        }
    }

    static func writeMarkerIfAbsent(monitorDir: URL) throws {
        let marker = monitorDir.appendingPathComponent(markerName)
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        try FileManager.default.createDirectory(at: monitorDir, withIntermediateDirectories: true)
        try Data((ISO8601DateFormatter().string(from: Date()) + "\n").utf8).write(to: marker)
    }

    /// When the hooks were installed, from the marker; nil when there is none.
    public static func installedAt(monitorDir: URL) -> Date? {
        let marker = monitorDir.appendingPathComponent(markerName)
        guard let data = try? Data(contentsOf: marker) else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return ISO8601DateFormatter().date(from: text)
            ?? ((try? FileManager.default.attributesOfItem(atPath: marker.path))?[.modificationDate] as? Date)
    }

    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: Date())
    }
}
