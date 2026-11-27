import CoreServices
import Foundation

/// What the menu shows after one sweep.
public struct Snapshot: Sendable, Equatable {
    public var rows: [Row]
    public var title: TitleModel
    public var hooksInstalled: Bool
    public var sessions: [Session]
    public var terminals: [Int32: TerminalApp]
    public var ttys: [Int32: String]

    public static let empty = Snapshot(
        rows: [], title: Summary.title(attention: 0), hooksInstalled: false, sessions: [], terminals: [:], ttys: [:])
}

/// Sweeps the sessions directory, the subagent store and the settings file under `home`, on a timer,
/// on file-system events and on demand, and publishes a `Snapshot` after each sweep.
public final class Monitor: @unchecked Sendable {
    public let home: URL
    public let sessionsDirectory: URL
    public let store: URL
    public let settings: URL
    public let monitorDirectory: URL
    let processes: ProcessTable
    let interval: TimeInterval
    let queue = DispatchQueue(label: "claude-monitor.sweep")
    var timer: DispatchSourceTimer?
    var stream: FSEventStreamRef?
    var streamRoot: String?
    var previous: [Session] = []
    var current = Snapshot.empty

    /// Called on the monitor's queue after every sweep.
    public var onSnapshot: ((Snapshot) -> Void)?

    public init(home: URL, processes: ProcessTable, interval: TimeInterval = 2) {
        self.home = home
        let claude = home.appendingPathComponent(".claude", isDirectory: true)
        sessionsDirectory = claude.appendingPathComponent("sessions", isDirectory: true)
        monitorDirectory = claude.appendingPathComponent("monitor", isDirectory: true)
        store = monitorDirectory.appendingPathComponent("subagents", isDirectory: true)
        settings = claude.appendingPathComponent("settings.json")
        self.processes = processes
        self.interval = interval
    }

    deinit {
        timer?.cancel()
        stopStream()
    }

    /// The latest snapshot.
    public var snapshot: Snapshot { queue.sync { current } }

    public func start() {
        queue.async { [self] in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.sweep() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Stops the timer and the file-system stream. Must not be called on the monitor's queue.
    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            stopStream()
            stopped = true
        }
    }

    var stopped = false

    /// Sweeps now and returns the snapshot.
    @discardableResult
    public func sweepNow() -> Snapshot {
        queue.sync { sweep() }
        return snapshot
    }

    /// Sweeps on the monitor's queue without waiting.
    public func sweepNowAsync() {
        queue.async { [weak self] in self?.sweep() }
    }

    func sweep() {
        dispatchPrecondition(condition: .onQueue(queue))
        updateStream()
        let decoded = SessionDecoder.decode(directory: sessionsDirectory)
        let live = Liveness.live(decoded: decoded, processes: processes, previous: previous, timeZone: .current)
        previous = live
        let installed = SettingsHooks.installed(settings: settings)
        let installedAt = SettingsHooks.installedAt(monitorDir: monitorDirectory)
        var startTimes: [Int32: Date] = [:]
        var terminals: [Int32: TerminalApp] = [:]
        var ttys: [Int32: String] = [:]
        for session in live {
            if let process = processes.process(session.pid) { startTimes[session.pid] = process.startTime }
            let located = TerminalLocator.locate(pid: session.pid, processes: processes)
            terminals[session.pid] = located.app
            ttys[session.pid] = located.tty
        }
        let now = Date()
        let counts = SubagentCounter.counts(
            store: store, live: live, startTimes: startTimes, installed: installed, installedAt: installedAt,
            now: now, stat: SubagentCounter.fileModificationTime)
        SubagentCounter.cleanup(store: store, live: live, now: now)
        var background: [String: [String]] = [:]
        var shown = live
        if installed {
            for session in live {
                background[session.sessionId] = SubagentCounter.backgroundTasks(store: store, sessionId: session.sessionId)
            }
            shown = Questions.apply(live) { SubagentCounter.questionAskedAt(store: store, sessionId: $0.sessionId) }
        }
        let rows = RowModel.rows(shown, counts: counts, terminals: terminals.mapValues(\.name), background: background)
        current = Snapshot(
            rows: rows, title: Summary.title(attention: Summary.attentionCount(shown)), hooksInstalled: installed,
            sessions: shown, terminals: terminals, ttys: ttys)
        onSnapshot?(current)
    }

    // MARK: - File-system events

    /// Watches the sessions directory and the monitor directory. A stream on a path that does not exist
    /// yet reports nothing, so while either is missing the nearest existing ancestor is watched instead,
    /// and the stream is moved when that changes. `~/.claude` itself is not watched once both exist:
    /// transcripts beneath it change constantly. Settings changes are picked up by the timer.
    func updateStream() {
        guard !stopped else { return }
        let fm = FileManager.default
        let paths = [sessionsDirectory, monitorDirectory].map { target -> String in
            var url = target
            while !fm.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
            return url.path
        }
        let root = Array(Set(paths)).sorted().joined(separator: "\n")
        guard root != streamRoot else { return }
        stopStream()
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let monitor = Unmanaged<Monitor>.fromOpaque(info).takeUnretainedValue()
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if changed.contains(where: monitor.isRelevant) { monitor.sweep() }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        guard let created = FSEventStreamCreate(
                nil, callback, &context, root.components(separatedBy: "\n") as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1,
                flags)
        else { return }
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
        stream = created
        streamRoot = root
    }

    func stopStream() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        streamRoot = nil
    }

    /// FSEvents reports real paths (`/private/var/…`), so the prefixes are real paths too:
    /// `resolvingSymlinksInPath` would strip `/private` and match nothing.
    lazy var watchedPrefixes: [String] = [sessionsDirectory, monitorDirectory, home.appendingPathComponent(".claude")]
        .map { Self.realPath($0.path) }

    /// The path with every symbolic link resolved, including `/var` → `/private/var`; for a path that does
    /// not exist yet, its nearest existing ancestor resolved and the rest appended.
    static func realPath(_ path: String) -> String {
        var existing = path
        var rest: [String] = []
        while !existing.isEmpty, existing != "/" {
            if let resolved = realpath(existing, nil) {
                defer { free(resolved) }
                return ([String(cString: resolved)] + rest.reversed()).joined(separator: "/")
            }
            rest.append((existing as NSString).lastPathComponent)
            existing = (existing as NSString).deletingLastPathComponent
        }
        return path
    }

    /// A change to the sessions or monitor directory, or to `~/.claude` itself (one of them created or removed).
    func isRelevant(_ path: String) -> Bool {
        let claude = watchedPrefixes[2]
        if path == claude || path == Self.realPath(home.path) { return true }
        return watchedPrefixes[0...1].contains { path == $0 || path.hasPrefix($0 + "/") }
            || (path.hasPrefix(claude + "/") && !path.dropFirst(claude.count + 1).contains("/"))
    }
}

/// Calls `action` when the Mac wakes from sleep. The notification centre is injected so tests can post
/// the notification; the app passes `NSWorkspace.shared.notificationCenter`.
public final class WakeObserver {
    public static let didWake = Notification.Name("NSWorkspaceDidWakeNotification")
    let token: NSObjectProtocol
    let center: NotificationCenter

    public init(center: NotificationCenter, action: @escaping () -> Void) {
        self.center = center
        token = center.addObserver(forName: Self.didWake, object: nil, queue: nil) { _ in action() }
    }

    deinit { center.removeObserver(token) }
}
