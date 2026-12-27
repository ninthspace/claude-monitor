#!/usr/bin/env bash
# Removes Claude Monitor's hooks from $HOME/.claude/settings.json first, so no Claude session
# runs a hook after the binary is gone, then the LaunchAgent, CLI link, app and subagent store.
# With CLAUDE_MONITOR_NO_LAUNCH=1 it leaves launchd and running processes alone.
set -euo pipefail

LABEL="local.claude-monitor"
APP="$HOME/Applications/ClaudeMonitor.app"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
BIN_LINK="$HOME/.local/bin/claude-monitor"
NO_LAUNCH="${CLAUDE_MONITOR_NO_LAUNCH:-}"

HOOKS="removed"
if [ -x "$APP/Contents/MacOS/claude-monitor" ]; then
    # Stops here, leaving everything installed, when the settings file cannot be updated.
    "$APP/Contents/MacOS/claude-monitor" uninstall-hooks
else
    HOOKS="left in place"
fi

if [ -z "$NO_LAUNCH" ]; then
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    # The job the menu's Install Update starts, if one is still loaded.
    launchctl bootout "gui/$(id -u)/$LABEL.update" 2>/dev/null || true
    pkill -f 'ClaudeMonitor.app/Contents/MacOS/claude-monitor$' 2>/dev/null || true
fi

rm -f "$AGENT" "$BIN_LINK"
rm -rf "$APP" "$HOME/.claude/monitor"
if [ "$HOOKS" = "removed" ]; then
    echo "Removed Claude Monitor and its hooks."
else
    echo "Removed Claude Monitor. The app was missing, so its hooks were left in $HOME/.claude/settings.json;"
    echo "they do nothing without the app. Run 'swift run -c release claude-monitor uninstall-hooks' from the repository to remove them."
fi
