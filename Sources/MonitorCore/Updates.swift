import Foundation

/// What `install.sh` wrote into the app's Info.plist: the version, the commit and the checkout it was
/// built from.
public struct InstalledBuild: Sendable, Equatable {
    public static let versionKey = "ClaudeMonitorVersion"
    public static let commitKey = "ClaudeMonitorCommit"
    public static let checkoutKey = "ClaudeMonitorCheckout"

    /// `git describe --tags --always --dirty` at install time.
    public var version: String
    /// The full commit hash.
    public var commit: String
    /// The checkout's absolute path.
    public var checkout: URL

    public init(version: String, commit: String, checkout: URL) {
        self.version = version
        self.commit = commit
        self.checkout = checkout
    }

    /// The build recorded in an Info.plist dictionary, or nil when the app was not installed from a git checkout.
    public init?(info: [String: Any]?) {
        guard let info,
            let version = info[Self.versionKey] as? String, !version.isEmpty,
            let commit = info[Self.commitKey] as? String, !commit.isEmpty,
            let checkout = info[Self.checkoutKey] as? String, !checkout.isEmpty
        else { return nil }
        self.init(version: version, commit: commit, checkout: URL(fileURLWithPath: checkout, isDirectory: true))
    }

    /// The build of the app holding this executable. `Bundle.main` alone misses it when the command
    /// line tool runs through its link in `~/.local/bin`, so the link is resolved first.
    public static var running: InstalledBuild? {
        guard let path = Bundle.main.executablePath else { return nil }
        let app = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return InstalledBuild(info: Bundle(url: app)?.infoDictionary)
    }
}

/// Runs git with arguments in a directory.
public protocol GitRunner: Sendable {
    func run(_ arguments: [String], in directory: URL) -> (status: Int32, output: String)
}

/// `/usr/bin/git`, never prompting: no terminal or SSH passphrase prompt, and killed after `timeout` seconds.
public struct SystemGit: GitRunner {
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 60) { self.timeout = timeout }

    public func run(_ arguments: [String], in directory: URL) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        if environment["GIT_SSH_COMMAND"] == nil {
            environment["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=15"
        }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (127, "\(error)") }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        var data = Data()
        let reader = DispatchQueue(label: "claude-monitor.git.read")
        let readDone = DispatchSemaphore(value: 0)
        reader.async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 2)
            readDone.wait()
            return (124, "git \(arguments.first ?? "") timed out after \(Int(timeout)) seconds")
        }
        readDone.wait()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, output)
    }
}

/// The outcome of a check.
public enum UpdateCheck: Sendable, Equatable {
    case upToDate(installed: String)
    /// `target` is what `update.sh` moves the checkout to: a tag, or `origin/main`.
    case available(installed: String, latest: String, target: String)
    case failed(String)
}

public enum Updates {
    public static let branch = "main"
    static var remoteBranch: String { "origin/\(branch)" }

    /// Compares the installed build with the checkout's remote. With `fetch` it first runs
    /// `git fetch --tags origin`; without, it uses what the last fetch brought.
    ///
    /// When the repository has release tags (`v1.2.3` or `1.2.3`), an update is a tag newer than the newest
    /// tag the installed commit contains. With no release tags, it is `origin/main` having commits the
    /// installed commit lacks.
    public static func check(installed: InstalledBuild, git: GitRunner, fetch: Bool) -> UpdateCheck {
        let dir = installed.checkout
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) else {
            return .failed("\(dir.path) is no longer a git checkout")
        }
        if fetch {
            let fetched = fetchOrigin(git: git, in: dir)
            guard fetched.status == 0 else { return .failed("git fetch failed: \(fetched.output)") }
        }
        guard git.run(["cat-file", "-e", "\(installed.commit)^{commit}"], in: dir).status == 0 else {
            return .failed("the installed commit \(installed.commit.prefix(12)) is not in \(dir.path)")
        }
        let tags = releaseTags(git.run(["tag", "--list"], in: dir).output)
        if let newest = tags.last {
            let contained = releaseTags(git.run(["tag", "--merged", installed.commit], in: dir).output).last
            if let contained, compare(contained.version, newest.version) != .orderedAscending {
                return .upToDate(installed: installed.version)
            }
            return .available(installed: installed.version, latest: newest.name, target: newest.name)
        }
        let behind = git.run(["rev-list", "--count", "\(installed.commit)..\(remoteBranch)"], in: dir)
        guard behind.status == 0, let count = Int(behind.output) else {
            return .failed("could not compare with \(remoteBranch): \(behind.output)")
        }
        guard count > 0 else { return .upToDate(installed: installed.version) }
        let latest = git.run(["rev-parse", "--short", remoteBranch], in: dir).output
        let commits = count == 1 ? "1 new commit" : "\(count) new commits"
        return .available(installed: installed.version, latest: "\(latest) (\(commits))", target: remoteBranch)
    }

    /// Rewrites a GitHub SSH remote to HTTPS for one command: a public repository needs no key or agent,
    /// and port 22 can be blocked or stall.
    static let httpsInsteadOfSSH = "url.https://github.com/.insteadOf=git@github.com:"

    /// `git fetch --tags origin` over HTTPS first, then as the remote is configured (SSH) if that fails.
    static func fetchOrigin(git: GitRunner, in dir: URL) -> (status: Int32, output: String) {
        let https = git.run(["-c", httpsInsteadOfSSH, "fetch", "--tags", "--quiet", "origin"], in: dir)
        if https.status == 0 { return https }
        let ssh = git.run(["fetch", "--tags", "--quiet", "origin"], in: dir)
        return ssh.status == 0 ? ssh : (ssh.status, "over HTTPS: \(https.output); over SSH: \(ssh.output)")
    }

    /// The release tags in `git tag --list` output, oldest version first. Other tags are ignored.
    static func releaseTags(_ output: String) -> [(name: String, version: [Int])] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let name = String(line).trimmingCharacters(in: .whitespaces)
            return version(name).map { (name, $0) }
        }.sorted { compare($0.version, $1.version) == .orderedAscending }
    }

    /// `v1.2.3` or `1.2.3` (any number of parts) as numbers; nil for anything else.
    static func version(_ tag: String) -> [Int]? {
        let digits = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), let number = Int(part) else { return nil }
            numbers.append(number)
        }
        return numbers
    }

    /// Compares versions part by part, a missing part counting as 0.
    static func compare(_ a: [Int], _ b: [Int]) -> ComparisonResult {
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// The label of the launchd job that installs an update, separate from the app's own job so it
    /// survives the app being stopped.
    public static let jobLabel = "local.claude-monitor.update"

    /// The launchd job that runs `scripts/update.sh <target>` once, logging to `log`.
    public static func jobPlist(checkout: URL, target: String, log: URL, home: String) -> [String: Any] {
        [
            "Label": jobLabel,
            "ProgramArguments": ["/bin/bash", checkout.appendingPathComponent("scripts/update.sh").path, target],
            "WorkingDirectory": checkout.path,
            "RunAtLoad": true,
            "StandardOutPath": log.path,
            "StandardErrorPath": log.path,
            "EnvironmentVariables": ["HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
        ]
    }
}
