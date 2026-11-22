#!/usr/bin/env bash
# Moves this checkout forward to an update and reinstalls Claude Monitor:
#   scripts/update.sh [target]
# target is a release tag, or origin/main (the default). The checkout must be on main with no
# changes to tracked files, and the move must be a fast-forward. install.sh then rebuilds,
# re-signs and restarts the app.
#
# `claude-monitor update` runs this in the terminal. The menu's Install Update runs it as its own
# launchd job (local.claude-monitor.update), because install.sh stops the app's job and everything
# in it. If it fails, it writes the reason to $HOME/.claude/monitor/update-failed for the app to show.
#
# The whole script is in one block, so bash has read all of it before git can change this file.
{
set -euo pipefail
cd "$(dirname "$0")/.."

TARGET="${1:-origin/main}"
FAILED="$HOME/.claude/monitor/update-failed"
mkdir -p "$(dirname "$FAILED")"
rm -f "$FAILED"

fail() {
    echo "claude-monitor update: $1" >&2
    echo "$1" > "$FAILED"
    exit 1
}
trap 'fail "update.sh stopped at line $LINENO (see the output above, or ~/.claude/monitor/update.log)"' ERR

echo "Updating $(pwd -P) to $TARGET ($(date))"

BRANCH="$(git symbolic-ref --quiet --short HEAD || true)"
[ "$BRANCH" = "main" ] || fail "the checkout is on ${BRANCH:-a detached HEAD}, not main"
git diff --quiet HEAD -- || fail "the checkout has uncommitted changes; commit or stash them first"

# HTTPS first (a public repo needs no SSH key, and port 22 can stall), then the remote as configured.
git -c url.https://github.com/.insteadOf=git@github.com: fetch --tags --quiet origin \
    || git fetch --tags --quiet origin
git merge --ff-only --quiet "$TARGET" || fail "main has commits that $TARGET lacks, so it cannot fast-forward"

trap - ERR
./scripts/install.sh || fail "install.sh failed (see ~/.claude/monitor/update.log)"
exit 0
}
