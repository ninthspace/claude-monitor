#!/usr/bin/env bash
# Builds Claude Monitor and installs it for the user in $HOME:
#   $HOME/Applications/ClaudeMonitor.app      the menu-bar app
#   $HOME/.local/bin/claude-monitor           the command-line tool (a link into the app)
#   $HOME/Library/LaunchAgents/local.claude-monitor.plist   opens the app at login
# and adds the SubagentStart, SubagentStop, SessionEnd and Stop hooks to $HOME/.claude/settings.json.
# From a git checkout it records the version, commit and checkout path in the app's Info.plist, for
# `claude-monitor update` and the menu's update check.
# Every path comes from $HOME. With CLAUDE_MONITOR_NO_LAUNCH=1 it does not quit, start or
# register the app with launchd, so it can run against a temporary HOME.
set -euo pipefail
cd "$(dirname "$0")/.."

LABEL="local.claude-monitor"
APP="$HOME/Applications/ClaudeMonitor.app"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
BIN_LINK="$HOME/.local/bin/claude-monitor"
NO_LAUNCH="${CLAUDE_MONITOR_NO_LAUNCH:-}"

swift build -c release
# Asked for, since where it is differs between Swift versions.
BUILT="$(swift build -c release --show-bin-path)/claude-monitor"

# Assemble and sign the new bundle beside the old one, then swap it in with a rename, so a
# hook never runs a half-copied or unsigned binary. The hook command skips a missing binary.
mkdir -p "$HOME/Applications"
STAGE="$(mktemp -d "$HOME/Applications/.claude-monitor-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
NEW="$STAGE/ClaudeMonitor.app"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources"
cp "$BUILT" "$NEW/Contents/MacOS/claude-monitor"
cp Resources/Info.plist "$NEW/Contents/Info.plist"
cp Resources/AppIcon.icns "$NEW/Contents/Resources/AppIcon.icns"

# Record the version, commit and checkout this was built from, for update checks. Written before
# signing, since the signature covers Info.plist.
if git rev-parse --git-dir >/dev/null 2>&1; then
    plutil -insert ClaudeMonitorVersion -string "$(git describe --tags --always --dirty)" "$NEW/Contents/Info.plist"
    plutil -insert ClaudeMonitorCommit -string "$(git rev-parse HEAD)" "$NEW/Contents/Info.plist"
    plutil -insert ClaudeMonitorCheckout -string "$(pwd -P)" "$NEW/Contents/Info.plist"
fi

# Sign with SIGN_IDENTITY, else the certificate from make-signing-cert.sh, else ad hoc.
# A certificate keeps the Automation permission across reinstalls; an ad hoc signature
# changes with every build, so macOS asks again for each terminal app.
LOCAL_CERT="Claude Monitor Local Signing"
if [ -z "${SIGN_IDENTITY:-}" ] && security find-certificate -c "$LOCAL_CERT" >/dev/null 2>&1; then
    SIGN_IDENTITY="$LOCAL_CERT"
fi
codesign --force --sign "${SIGN_IDENTITY:--}" --identifier "$LABEL" "$NEW"

if [ -e "$APP" ]; then
    mv "$APP" "$STAGE/previous.app"
fi
mv "$NEW" "$APP"
# Register the app so its claude-monitor:// links open it.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"

mkdir -p "$(dirname "$BIN_LINK")"
ln -sf "$APP/Contents/MacOS/claude-monitor" "$BIN_LINK"

mkdir -p "$(dirname "$AGENT")"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP/Contents/MacOS/claude-monitor</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
PLIST

"$APP/Contents/MacOS/claude-monitor" install-hooks

# Restart the app only once the hooks are in, so a settings error leaves the old app running.
if [ -z "$NO_LAUNCH" ]; then
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    # Matches the app (the bundle binary with no arguments), not `claude-monitor hook` processes.
    pkill -f 'ClaudeMonitor.app/Contents/MacOS/claude-monitor$' 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$AGENT"
fi

echo "Installed $APP"
echo "CLI: $BIN_LINK"
echo "The first click on a session in each terminal app asks for Automation permission; allow it."
