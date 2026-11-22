import AppKit
import MonitorCore

/// Checks for updates by hand and about once a day, and installs one when asked.
///
/// A check runs `git fetch` in the checkout the app was installed from. Installing runs
/// `scripts/update.sh` as its own launchd job, since `install.sh` stops the app's job and everything in it.
final class UpdateController {
    static let lastCheckKey = "LastUpdateCheck"
    /// `defaults write local.claude-monitor AutomaticUpdateChecks -bool false` turns the daily check off.
    static let automaticKey = "AutomaticUpdateChecks"
    static let interval: TimeInterval = 24 * 60 * 60

    let installed = InstalledBuild.running
    let home: URL
    let queue = DispatchQueue(label: "claude-monitor.updates")
    let defaults = UserDefaults.standard
    private(set) var state: UpdateMenuState = .idle { didSet { if state != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    var timer: Timer?
    var installPoll: Timer?
    var target: String?

    var monitorDir: URL { home.appendingPathComponent(".claude/monitor", isDirectory: true) }
    var failedFile: URL { monitorDir.appendingPathComponent("update-failed") }
    var logFile: URL { monitorDir.appendingPathComponent("update.log") }

    init(home: URL) {
        self.home = home
    }

    /// Shows what the last fetch already brought, without the network, then checks once an hour whether a
    /// day has passed since the last fetch.
    func start() {
        guard installed != nil else { return }
        run(fetch: false, manual: false)
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in self?.checkIfDue() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.checkIfDue() }
    }

    func checkIfDue() {
        guard defaults.object(forKey: Self.automaticKey) as? Bool ?? true else { return }
        let last = defaults.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= Self.interval else { return }
        run(fetch: true, manual: false)
    }

    /// Check for Updates…
    func checkByHand() {
        guard installed != nil else {
            alert("Claude Monitor can't update itself",
                  "This copy wasn't installed by scripts/install.sh from a git checkout. Reinstall it from the checkout to turn on updates.")
            return
        }
        run(fetch: true, manual: true)
    }

    func run(fetch: Bool, manual: Bool) {
        guard let installed, state != .checking, state != .installing else { return }
        let before = state
        if manual { state = .checking }
        queue.async { [weak self] in
            let result = Updates.check(installed: installed, git: SystemGit(), fetch: fetch)
            DispatchQueue.main.async { self?.finish(result, fetched: fetch, manual: manual, before: before) }
        }
    }

    func finish(_ result: UpdateCheck, fetched: Bool, manual: Bool, before: UpdateMenuState) {
        switch result {
        case .available(_, let latest, let target):
            if fetched { defaults.set(Date(), forKey: Self.lastCheckKey) }
            self.target = target
            state = .available(latest: latest)
            if manual { offerInstall(result) }
        case .upToDate(let version):
            if fetched { defaults.set(Date(), forKey: Self.lastCheckKey) }
            target = nil
            state = .idle
            if manual { alert("Claude Monitor is up to date", "You have \(version), the newest version.") }
        case .failed(let reason):
            // An automatic check that fails keeps what was known and tries again in an hour.
            state = before
            if manual { alert("Couldn't check for updates", reason) }
        }
    }

    func offerInstall(_ result: UpdateCheck) {
        guard case .available(let version, let latest, _) = result else { return }
        if confirm("Update available", "\(latest) is available; you have \(version).\n\n\(Self.restartNote)", button: "Install") {
            install()
        }
    }

    static let restartNote =
        "Installing pulls the checkout, rebuilds the app and restarts it, which takes about a minute."

    /// Update Available: Install…
    func installByHand() {
        guard case .available(let latest) = state else { return }
        if confirm("Install \(latest)?", Self.restartNote, button: "Install") { install() }
    }

    func install() {
        guard let installed, let target else { return }
        do {
            try FileManager.default.createDirectory(at: monitorDir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: failedFile)
            let plist = Updates.jobPlist(checkout: installed.checkout, target: target, log: logFile, home: home.path)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            let plistFile = monitorDir.appendingPathComponent("\(Updates.jobLabel).plist")
            try data.write(to: plistFile, options: .atomic)
            let domain = "gui/\(getuid())"
            // A job left from an earlier update has exited; replace it.
            _ = launchctl(["bootout", "\(domain)/\(Updates.jobLabel)"])
            let (status, output) = launchctl(["bootstrap", domain, plistFile.path])
            guard status == 0 else { throw UpdateError(message: "launchctl bootstrap failed: \(output)") }
        } catch {
            alert("Couldn't start the update", "\(error)")
            return
        }
        let previous = state
        state = .installing
        // Success restarts the app, so only a failure is seen here.
        installPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self, let reason = try? String(contentsOf: self.failedFile, encoding: .utf8) else { return }
            timer.invalidate()
            self.state = previous
            self.alert("The update failed",
                       reason.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\nThe full output is in \(self.logFile.path).")
        }
    }

    func launchctl(_ arguments: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (127, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func alert(_ title: String, _ text: String) {
        _ = confirm(title, text, button: nil)
    }

    /// Shows an alert; with `button`, also a Cancel button, returning whether `button` was chosen.
    func confirm(_ title: String, _ text: String, button: String?) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        if let button {
            alert.addButton(withTitle: button)
            alert.addButton(withTitle: "Later")
        }
        return alert.runModal() == .alertFirstButtonReturn
    }
}

struct UpdateError: Error, CustomStringConvertible {
    var message: String
    var description: String { message }
}
