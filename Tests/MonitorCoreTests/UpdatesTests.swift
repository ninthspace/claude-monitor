import Foundation
import Testing

@testable import MonitorCore

/// Update checks against real git repositories: a bare `origin` and a clone of it standing in for the
/// checkout the app was installed from. No network.
@Suite("Update checks")
struct UpdatesTests {
    /// Runs a command, failing the test on a non-zero exit; returns its trimmed output.
    @discardableResult
    static func sh(_ command: String, in dir: URL, env: [String: String] = [:]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = dir
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_AUTHOR_NAME"] = "Test"; environment["GIT_AUTHOR_EMAIL"] = "test@example.com"
        environment["GIT_COMMITTER_NAME"] = "Test"; environment["GIT_COMMITTER_EMAIL"] = "test@example.com"
        environment.merge(env) { $1 }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        try #require(process.terminationStatus == 0, "`\(command)` failed: \(output)")
        return output
    }

    /// `origin` (bare), `upstream` (a clone that pushes new work) and `checkout` (the installed clone).
    struct Repos {
        let root: URL
        var origin: URL { root.appendingPathComponent("origin.git") }
        var upstream: URL { root.appendingPathComponent("upstream") }
        var checkout: URL { root.appendingPathComponent("checkout") }

        /// Commits in `upstream` and pushes it, with an optional tag.
        func publish(_ message: String, tag: String? = nil) throws {
            try sh("echo '\(message)' >> file && git add file && git commit -qm '\(message)'", in: upstream)
            if let tag { try sh("git tag \(tag)", in: upstream) }
            try sh("git push -q --tags origin main", in: upstream)
        }

        /// The build as install.sh would record it from `checkout` now.
        func installed() throws -> InstalledBuild {
            InstalledBuild(
                version: try sh("git describe --tags --always --dirty", in: checkout),
                commit: try sh("git rev-parse HEAD", in: checkout), checkout: checkout)
        }
    }

    static func repos() throws -> Repos {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("monitor-updates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repos = Repos(root: root.resolvingSymlinksInPath())
        try sh("git init -q --bare -b main origin.git && git clone -q origin.git upstream 2>/dev/null", in: repos.root)
        try sh("git checkout -q -b main", in: repos.upstream)
        try repos.publish("first")
        try sh("git clone -q origin.git checkout", in: repos.root)
        return repos
    }

    @Test("With no tags: up to date at origin/main, then one new commit is an update to origin/main")
    func untagged() throws {
        let repos = try Self.repos()
        let installed = try repos.installed()
        #expect(Updates.check(installed: installed, git: SystemGit(), fetch: true) == .upToDate(installed: installed.version))
        try repos.publish("second")
        // Without a fetch the checkout has not seen it yet.
        #expect(Updates.check(installed: installed, git: SystemGit(), fetch: false) == .upToDate(installed: installed.version))
        let tip = try Self.sh("git rev-parse --short HEAD", in: repos.upstream)
        #expect(Updates.check(installed: installed, git: SystemGit(), fetch: true)
            == .available(installed: installed.version, latest: "\(tip) (1 new commit)", target: "origin/main"))
        // Once fetched, a check without the network still sees it (as the app does at launch).
        #expect(Updates.check(installed: installed, git: SystemGit(), fetch: false)
            == .available(installed: installed.version, latest: "\(tip) (1 new commit)", target: "origin/main"))
    }

    @Test("With tags: untagged commits are not an update; a newer tag is, compared as numbers not text")
    func tagged() throws {
        let repos = try Self.repos()
        try repos.publish("1.9", tag: "v1.9.0")
        try Self.sh("git pull -q --ff-only", in: repos.checkout)
        let installed = try repos.installed()
        #expect(installed.version == "v1.9.0")
        try repos.publish("work in progress")
        #expect(Updates.check(installed: installed, git: SystemGit(), fetch: true) == .upToDate(installed: "v1.9.0"))
        try repos.publish("1.10", tag: "v1.10.0")
        try Self.sh("git tag not-a-release && git tag v2.0-beta && git push -q --tags origin", in: repos.upstream)
        #expect(Updates.check(installed: installed, git: SystemGit(), fetch: true)
            == .available(installed: "v1.9.0", latest: "v1.10.0", target: "v1.10.0"))
    }

    @Test("A checkout that has gone, or lacks the installed commit, fails the check")
    func failures() throws {
        let repos = try Self.repos()
        var installed = try repos.installed()
        installed.commit = String(repeating: "a", count: 40)
        guard case .failed = Updates.check(installed: installed, git: SystemGit(), fetch: false) else {
            Issue.record("expected a failure for a missing commit"); return
        }
        installed.checkout = repos.root.appendingPathComponent("nowhere")
        guard case .failed = Updates.check(installed: installed, git: SystemGit(), fetch: false) else {
            Issue.record("expected a failure for a missing checkout"); return
        }
    }

    /// Fails any git command that has the HTTPS rewrite, and runs the rest for real.
    struct NoHTTPS: GitRunner {
        func run(_ arguments: [String], in directory: URL) -> (status: Int32, output: String) {
            if arguments.contains(Updates.httpsInsteadOfSSH) { return (128, "port 443 blocked") }
            return SystemGit().run(arguments, in: directory)
        }
    }

    @Test("A fetch that fails over HTTPS falls back to the remote as configured")
    func fetchFallback() throws {
        let repos = try Self.repos()
        let installed = try repos.installed()
        try repos.publish("second")
        guard case .available = Updates.check(installed: installed, git: NoHTTPS(), fetch: true) else {
            Issue.record("expected the SSH fallback to fetch the new commit"); return
        }
    }

    @Test("Release tags parse as v1.2.3 or 1.2.3 and compare part by part")
    func versions() {
        #expect(Updates.version("v1.2.3") == [1, 2, 3])
        #expect(Updates.version("10.0") == [10, 0])
        #expect(Updates.version("v1.2-beta") == nil)
        #expect(Updates.version("release") == nil)
        #expect(Updates.version("v") == nil)
        #expect(Updates.version("1..2") == nil)
        #expect(Updates.compare([1, 10], [1, 9]) == .orderedDescending)
        #expect(Updates.compare([1, 2], [1, 2, 0]) == .orderedSame)
        #expect(Updates.releaseTags("v1.10.0\nv1.9.0\nfoo\n1.2").map(\.name) == ["1.2", "v1.9.0", "v1.10.0"])
    }

    @Test("The installed build is read from Info.plist keys, and is nil when any is missing")
    func installedBuild() {
        let info: [String: Any] = [
            InstalledBuild.versionKey: "v1.0.0", InstalledBuild.commitKey: "abc", InstalledBuild.checkoutKey: "/src/cm",
        ]
        #expect(InstalledBuild(info: info) == InstalledBuild(version: "v1.0.0", commit: "abc", checkout: URL(fileURLWithPath: "/src/cm", isDirectory: true)))
        var partial = info
        partial[InstalledBuild.commitKey] = nil
        #expect(InstalledBuild(info: partial) == nil)
        #expect(InstalledBuild(info: nil) == nil)
    }

    @Test("The menu shows the update items above Quit, and none without an update state")
    func menuItems() {
        var snapshot = Snapshot.empty
        snapshot.hooksInstalled = true
        #expect(MenuBuilder.items(snapshot: snapshot).suffix(2) == [.separator, .quit])
        #expect(MenuBuilder.items(snapshot: snapshot, update: .idle).suffix(2)
            == [.command(.checkForUpdates, "Check for Updates…", enabled: true), .quit])
        #expect(MenuBuilder.items(snapshot: snapshot, update: .checking).suffix(2)
            == [.command(.checkForUpdates, "Checking for Updates…", enabled: false), .quit])
        #expect(MenuBuilder.items(snapshot: snapshot, update: .available(latest: "v1.1.0")).suffix(3) == [
            .command(.installUpdate, "Update Available: Install v1.1.0…", enabled: true),
            .command(.checkForUpdates, "Check for Updates…", enabled: true), .quit,
        ])
        #expect(MenuBuilder.items(snapshot: snapshot, update: .installing).suffix(2)
            == [.command(.installUpdate, "Installing Update…", enabled: false), .quit])
        // The installed version, greyed, follows the update items whatever their state.
        #expect(MenuBuilder.items(snapshot: snapshot, update: .idle, version: "e9fd7e1").suffix(3) == [
            .command(.checkForUpdates, "Check for Updates…", enabled: true), .info("Version e9fd7e1"), .quit,
        ])
        #expect(MenuBuilder.items(snapshot: snapshot, update: .installing, version: "v1.0.0").suffix(3) == [
            .command(.installUpdate, "Installing Update…", enabled: false), .info("Version v1.0.0"), .quit,
        ])
        // Checking and back changes only text, so an open menu updates in place.
        let idle = MenuBuilder.items(snapshot: snapshot, update: .idle)
        let checking = MenuBuilder.items(snapshot: snapshot, update: .checking)
        #expect(MenuBuilder.update(from: idle, to: checking, menuOpen: true) == .inPlace)
    }

    @Test("The install job runs update.sh with the target once, logging, with HOME and a plain PATH")
    func jobPlist() {
        let plist = Updates.jobPlist(
            checkout: URL(fileURLWithPath: "/src/cm"), target: "v1.1.0",
            log: URL(fileURLWithPath: "/h/.claude/monitor/update.log"), home: "/h")
        #expect(plist["Label"] as? String == "local.claude-monitor.update")
        #expect(plist["ProgramArguments"] as? [String] == ["/bin/bash", "/src/cm/scripts/update.sh", "v1.1.0"])
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["KeepAlive"] == nil)
        #expect((plist["EnvironmentVariables"] as? [String: String])?["HOME"] == "/h")
    }
}

/// `scripts/update.sh`, run in a clone with a stand-in install.sh that only records that it ran.
@Suite("update.sh")
struct UpdateScriptTests {
    typealias T = UpdatesTests

    static var script: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/update.sh")
    }

    /// Repos whose checkout has the real update.sh and a fake install.sh, committed upstream.
    static func repos() throws -> (T.Repos, home: URL) {
        let repos = try T.repos()
        let scripts = repos.upstream.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: script, to: scripts.appendingPathComponent("update.sh"))
        try "#!/bin/bash\ngit rev-parse HEAD > \"$HOME/installed\"\n"
            .write(to: scripts.appendingPathComponent("install.sh"), atomically: true, encoding: .utf8)
        try T.sh("chmod +x scripts/*.sh && git add scripts && git commit -qm scripts && git push -q origin main", in: repos.upstream)
        try T.sh("git pull -q --ff-only", in: repos.checkout)
        let home = repos.root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return (repos, home)
    }

    /// Runs update.sh; returns its exit status and what it wrote to update-failed, if anything.
    static func run(_ repos: T.Repos, home: URL, target: String? = nil) throws -> (Int32, String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [repos.checkout.appendingPathComponent("scripts/update.sh").path] + (target.map { [$0] } ?? [])
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let failed = try? String(contentsOf: home.appendingPathComponent(".claude/monitor/update-failed"), encoding: .utf8)
        return (process.terminationStatus, failed)
    }

    @Test("Fast-forwards main to origin/main and runs install.sh at the new commit")
    func success() throws {
        let (repos, home) = try Self.repos()
        try repos.publish("second")
        let tip = try T.sh("git rev-parse HEAD", in: repos.upstream)
        let (status, failed) = try Self.run(repos, home: home)
        #expect(status == 0)
        #expect(failed == nil)
        #expect(try T.sh("git rev-parse HEAD", in: repos.checkout) == tip)
        #expect(try String(contentsOf: home.appendingPathComponent("installed"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) == tip)
    }

    @Test("Moves to a tag rather than the tip of main when given one")
    func tag() throws {
        let (repos, home) = try Self.repos()
        try repos.publish("1.0", tag: "v1.0.0")
        let tagged = try T.sh("git rev-parse HEAD", in: repos.upstream)
        try repos.publish("after")
        #expect(try Self.run(repos, home: home, target: "v1.0.0").0 == 0)
        #expect(try T.sh("git rev-parse HEAD", in: repos.checkout) == tagged)
    }

    @Test("Refuses a dirty checkout, another branch and a diverged main, saying why, without installing")
    func refusals() throws {
        let (repos, home) = try Self.repos()
        try repos.publish("second")

        try "local edit\n".write(to: repos.checkout.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        var (status, failed) = try Self.run(repos, home: home)
        #expect(status != 0)
        #expect(failed?.contains("uncommitted changes") == true)
        try T.sh("git checkout -q -- file", in: repos.checkout)

        try T.sh("git checkout -q -b feature", in: repos.checkout)
        (status, failed) = try Self.run(repos, home: home)
        #expect(status != 0)
        #expect(failed?.contains("on feature, not main") == true)
        try T.sh("git checkout -q main", in: repos.checkout)

        try T.sh("echo mine > other && git add other && git commit -qm mine", in: repos.checkout)
        (status, failed) = try Self.run(repos, home: home)
        #expect(status != 0)
        #expect(failed?.contains("cannot fast-forward") == true)

        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("installed").path))
    }
}
