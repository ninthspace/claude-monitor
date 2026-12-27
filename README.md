# Claude Monitor

An unofficial tool, not affiliated with or endorsed by Anthropic.

A macOS menu-bar app that lists every running Claude Code session: the directory it runs in, whether it is waiting for you, busy or idle, how many subagents it is running, and the title of its terminal tab. The menu-bar item shows how many sessions are waiting. Clicking a session brings its terminal tab to the front, in Ghostty, iTerm or Terminal.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/menu-dark.png">
  <img src="images/menu-light.png" width="248" alt="The Claude Monitor menu: two waiting sessions above a separator, then busy and idle sessions with their tab titles and subagent and background-shell badges">
</picture>

The picture is drawn by `claude-monitor debug-screenshot` from made-up sessions, with the app's own rows, dots and badges.

## Install

```bash
./scripts/make-signing-cert.sh   # once
./scripts/install.sh
```

`install.sh` builds the app and installs:

- `~/Applications/ClaudeMonitor.app`: the menu-bar app.
- `~/.local/bin/claude-monitor`: the command-line tool, a link to the binary inside the app.
- `~/Library/LaunchAgents/local.claude-monitor.plist`: opens the app at login.
- Four hooks in `~/.claude/settings.json`: `SubagentStart`, `SubagentStop` and `SessionEnd`, which keep the subagent count, and `Stop`, which records each session's background tasks at the end of every turn and whether the turn's reply ended with a question. Before it changes the file, `install.sh` writes a backup beside it named `settings.json.claude-monitor-backup-<date>`. Every other key and hook is left as it was, though the file is rewritten with its keys sorted. A second install changes nothing when the hooks are already there.

Reinstalling replaces the app and restarts it. The new app is built and signed beside the old one and then swapped in, so a hook that runs during the reinstall never runs a half-copied binary.

`make-signing-cert.sh` creates a self-signed code-signing certificate, "Claude Monitor Local Signing", in your login keychain. `install.sh` signs with it when it exists, otherwise with `SIGN_IDENTITY` if set, otherwise ad hoc. macOS ties the Automation permission (below) to the signature: with the certificate you allow each terminal once, while an ad hoc build asks again after every reinstall. The first time `codesign` uses the key, macOS may ask for your login keychain password; choose Always Allow.

To remove it, run `./scripts/uninstall.sh`. It takes the hooks out of `settings.json` first, then removes the LaunchAgent, the link, the app and `~/.claude/monitor`. If the app is already gone, the hooks stay in place, where they do nothing, and the script says how to remove them.

`install.sh` and `uninstall.sh` take every path from `HOME`. With `CLAUDE_MONITOR_NO_LAUNCH=1` they leave launchd and running processes alone, so they can be tried against a temporary `HOME`.

## Updates

Claude Monitor updates by rebuilding from the checkout it was installed from, the same way `install.sh` installs it. A downloaded build would carry a different signature, and macOS would then ask again for the Automation permission. `install.sh` records the version (`git describe --tags --always`), the commit and the checkout's path in the app's `Info.plist`.

A check runs `git fetch --tags` in the checkout, over HTTPS when the remote is a GitHub SSH address (a public repository needs no SSH key, and port 22 can be blocked), and over SSH if that fails. When the repository has release tags (`v1.2.3` or `1.2.3`), an update is a tag newer than any the installed commit contains, so commits after the newest tag are not offered. With no release tags, an update is `origin/main` having commits the installed commit lacks.

- **By hand:** `claude-monitor update --check` says whether an update is available. `claude-monitor update` also installs it. Check for Updates… in the menu does the same, and asks before installing.
- **Automatically:** about once a day the app checks in the background. When there is an update the menu shows Update Available: Install …. It installs only when you click it, since installing restarts the app. To turn the daily check off: `defaults write local.claude-monitor AutomaticUpdateChecks -bool false`.

Installing runs `scripts/update.sh`. It fast-forwards `main` to the update, then runs `install.sh`, which rebuilds, re-signs and restarts the app. It stops without changing anything when the checkout is on another branch, has uncommitted changes to tracked files, or has local commits that make a fast-forward impossible. From the menu it runs as its own launchd job, `local.claude-monitor.update`, because `install.sh` stops the app's own job and everything in it. Its output goes to `~/.claude/monitor/update.log`, and if it fails the app says why.

## The menu-bar item

- **Nothing waiting:** an orange eight-pointed star.
- **Sessions waiting:** an orange pill holding a white star and the number of waiting sessions.

The tooltip says how many sessions are waiting.

## The menu

Sessions that are waiting for you come first, in bold with an orange dot, above a separator. The others follow. Each group is in alphabetical order of directory.

- **Dot:** filled orange for waiting, filled blue for busy, an empty grey ring for idle or any other state.
- **Name:** the last part of the session's directory. When two sessions share a directory, each also shows the short part of its session name (`claude-monitor 5c`).
- **Detail:** a waiting session shows what it is waiting for when that is something other than input. A session in another state, such as `compacting`, shows the state.
- **Badge:** the number of subagents the session is running, and `▸` with the number of background shells (started with `run_in_background`), when there are any, in a grey capsule at the right of the row's first line. The badges of all rows share one right edge. The shell count is as of the end of the session's last turn.
- **Second line:** the title of the session's terminal tab: the name you gave the tab, or else the title Claude sets to the session's topic. Titles over 60 characters are cut with "…".
- **Tooltip:** the session's full directory, its terminal app, and the descriptions of its background tasks.

Below the sessions are Check for Updates… and, when an update is available, Update Available: Install …. While a check or an install runs, its item says so and can't be clicked. Below them, greyed, is the installed version (`Version v1.2.3`, or a commit such as `Version e9fd7e1` before the first release tag).

The last item is Quit Claude Monitor. It has no ⌘Q shortcut, because a menu item with a shortcut makes macOS keep a column for it at the right of every row, which would leave a gap after the badges.

When the hooks are not in `settings.json`, the menu shows "Hooks not installed — run install.sh". With no sessions it shows "No Claude sessions".

The menu keeps the size it opened with: a change that adds or removes a line while it is open (a session starting or ending, a tab title appearing) is applied when it closes. Changes of text are applied at once.

## How it finds sessions

Claude Code writes a file for each running session to `~/.claude/sessions/<pid>.json`, with its directory, its state (`waiting`, `busy`, `idle`) and when the state last changed. Claude Monitor reads these files every 2 seconds, and at once when one changes. A file counts only while its process runs and that process started when the file says it did, so a file left behind by a crashed session, or a pid reused by another process, is ignored. A file that cannot be read for a moment keeps its last good state.

A session counts as needing attention only when its state is `waiting`. An `idle` session whose last reply ended with `?` (ignoring trailing whitespace and Markdown marks) is shown as `waiting` with the detail `question`, in the menu, the count and `sessions.json`, until its next turn. The `Stop` hook records the question; one recorded more than 10 seconds before the session last changed state, as after an interrupted turn, is ignored.

## Subagent count

The hooks run `claude-monitor hook`, which records each running subagent as a file under `~/.claude/monitor/subagents/<session>/`. A file is added when a subagent starts and marked stopped when it stops. A subagent counts while it runs. A stopped one also counts while its transcript is still being written, because a hook from another plugin can keep a subagent going after its first stop. An entry with no transcript activity for 30 minutes stops counting, which covers a subagent killed without a stop. The app never reads transcripts, only when they were last changed.

The hook never prints anything and always exits 0, so it cannot block or change what Claude does. It accepts session and agent ids made only of letters, digits, `-` and `_`, and ignores anything else.

A session that was already running when the hooks were installed shows `–` for its subagent count until a hook fires for it, since Claude Code may not pick up new hooks in a running session.

## Clicking a session

Clicking a row brings the session's terminal tab to the front. Claude Monitor finds the terminal app from the session's parent processes, and the tab from the session's tty. It then asks that app, through AppleScript, to select the tab holding that tty and raise its window:

- **Ghostty:** selects the tab, activates the window and focuses the terminal.
- **iTerm:** selects the session, its tab and the window.
- **Terminal:** selects the tab and brings its window to the front.

If the tab cannot be found, as for a session inside tmux or over ssh, or the terminal app is not one of these three, the click brings the terminal app to the front instead.

The first click on a session in each terminal app asks for Automation permission. If you deny it, the row says "Allow Claude Monitor to control {app} in System Settings › Privacy & Security › Automation" until a later click works.

Tab titles are read the same way, in the background: when the menu opens, when sessions start or end, when a session's state changes (at most once a second), and once a minute otherwise.

## Command line

```
claude-monitor                    Run the menu-bar app (also what the app runs).
claude-monitor hook               Read one hook payload on stdin and update the subagent store.
claude-monitor install-hooks      Add the hooks to ~/.claude/settings.json.
claude-monitor uninstall-hooks    Remove them.
claude-monitor focus <pid>        Ask the running app to bring that session's terminal tab forward,
                                  as clicking its menu row does (opens claude-monitor://focus/<pid>).
claude-monitor sessions --json    Print ~/.claude/monitor/sessions.json, which the app writes, with appRunning added.
claude-monitor debug-menu [--titles]
                                  Print the menu as text, with tab titles when asked.
claude-monitor debug-screenshot <path.png> [--dark]
                                  Draw the menu for made-up sessions to a PNG.
```

`install-hooks` and `uninstall-hooks` stop with an error, and leave `settings.json` untouched, when it is not valid JSON (comments are not allowed) or its `hooks` are not shaped as Claude Code expects. They keep the file's permissions and write through a symbolic link to its target.

Other tools can open the link `claude-monitor://focus/<pid>` themselves (`open -g claude-monitor://focus/<pid>`); the app is registered for it when `install.sh` runs. A pid with no live session is ignored and logged.

The link `claude-monitor://open?path=<folder>` takes a folder instead, percent-encoded, with `~` for your home folder. It brings forward the tab of a session running in that folder, or in one inside it; of several, the one that changed state last. With none, it opens a new tab or window (the terminal app decides) there in the terminal app your sessions use, or else in Ghostty, iTerm or Terminal, whichever is installed first in that order. A path that is not a folder is ignored and logged. The link never runs a command. The app's `Info.plist` lists the links it answers under `ClaudeMonitorLinks`, so a tool can check before writing one.

## Files

- `~/.claude/sessions/*.json`: written by Claude Code, read by Claude Monitor.
- `~/.claude/settings.json`: the four hooks.
- `~/.claude/monitor/subagents/`: the subagent store the hooks write.
- `~/.claude/monitor/hooks-installed-at`: when the hooks were first installed.
- `~/.claude/monitor/sessions.json`: written by the app after each change: every live session with its state, tab title and terminal, in alphabetical order of display name (tab title, else folder), for other tools such as a Stream Deck plugin. `claude-monitor sessions --json` prints it.

## Development

```bash
swift test
```

The package has three targets: `MonitorCore` (everything that can be tested without AppKit: reading session files, liveness, the hook, the subagent count, the settings merge, the menu's contents and the AppleScript), the `claude-monitor` executable (the menu bar and the command line), and `MonitorCoreTests`. Tests use temporary directories and a temporary `HOME`, never your `~/.claude`.
