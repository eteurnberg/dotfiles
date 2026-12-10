#!/usr/bin/env bash
#
# Tests for tmux/scripts/agent-status.
#
# Runs the script against a private tmux server (-L agent-status-test), never
# the default one. A control-mode client stands in for the attached, focused
# terminal. Cases are labelled with the brief's requirement, "R<n>: ...".
#
#   ./tests/agent-status.sh     exits 0 when every case passes

set -uo pipefail

ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/tmux/scripts/agent-status"
SOCKET_NAME=agent-status-test
FAILURES=0
WORK="$(mktemp -d)"

T() { tmux -L "$SOCKET_NAME" "$@"; }

cleanup() {
    exec 3>&- 2>/dev/null
    T kill-server 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

check() {
    local label="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then
        printf '  ok    %s\n' "$label"
    else
        printf '  FAIL  %s\n          want=[%s] got=[%s]\n' "$label" "$want" "$got"
        FAILURES=$((FAILURES + 1))
    fi
}

# hook <pane> <event> [VAR=value...]: runs the script as a Claude Code hook
# would, and fails the case if it prints anything.
hook() {
    local pane="$1" event="$2" output
    shift 2
    output=$(echo '{}' | env TMUX_PANE="$pane" CLAUDE_CODE_ENTRYPOINT=cli \
        CLAUDE_PID="$$" "$@" /bin/bash "$SCRIPT" hook "$event" 2>&1)
    check "All: hook $event on $pane is silent" "" "$output"
}

state() { T display -p -t "$1" '#{@agent_state}'; }
pid_of() { T display -p -t "$1" '#{@agent_pid}'; }
window_opt() { T show -wv -t "$1" "$2"; }

# new_pane <session>: a fresh single-pane window; prints its pane id.
new_pane() { T new-window -d -P -F '#{pane_id}' -t "$1:"; }

# The test runner may itself be inside tmux; nothing may leak from that.
unset TMUX_PANE CLAUDE_PID CLAUDE_CODE_ENTRYPOINT

T -f /dev/null new-session -d -s main -x 120 -y 40
T set -wg monitor-activity on
TMUX="$(T display -p '#{socket_path},#{pid},0')"
export TMUX

echo "no client attached"
P=$(new_pane main)
hook "$P" prompt
check "R1: prompt with no client attached → working" working "$(state "$P")"

mkfifo "$WORK/control"
T -C attach -t main <"$WORK/control" >/dev/null 2>&1 &
exec 3>"$WORK/control"
until [ -n "$(T list-clients -F x)" ]; do sleep 0.05; done

echo "R1: states"
P=$(new_pane main)
hook "$P" session-start
check "R1: session-start leaves no state" "" "$(state "$P")"
check "R1: session-start records the claude pid" "$$" "$(pid_of "$P")"

if [ "$FAILURES" -eq 0 ]; then
    echo "all passed"
else
    echo "$FAILURES failed"
    exit 1
fi
