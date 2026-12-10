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

sweep() { /bin/bash "$SCRIPT" sweep; }
state() { T display -p -t "$1" '#{@agent_state}'; }
pid_of() { T display -p -t "$1" '#{@agent_pid}'; }
window_opt() { T show -wv -t "$1" "$2"; }

# new_pane <session>: a fresh single-pane window; prints its pane id.
new_pane() { T new-window -d -P -F '#{pane_id}' -t "$1:"; }

# clear_states: no pane has a state, so lists and counts start empty.
clear_states() {
    local pane
    while read -r pane; do
        T set -pu -t "$pane" @agent_state \; set -pu -t "$pane" @agent_since
    done < <(T list-panes -a -F '#{pane_id}')
}

# aged <pane> <seconds>: backdates @agent_since instead of sleeping.
aged() { T set -p -t "$1" @agent_since "$(($(date +%s) - $2))"; }

FOOTER='Esc to cancel'

# dialog_pane <session> <text>: a fresh window showing <text> (printf %b) like
# a Claude dialog; waits until it is drawn and prints the pane id.
dialog_pane() {
    local pane tries=0
    # shellcheck disable=SC2016 # $DIALOG expands in the pane's shell
    pane=$(T new-window -d -P -F '#{pane_id}' -t "$1:" -e "DIALOG=$2" \
        'printf "%b\n" "$DIALOG"; exec sleep 3600')
    until grep -qF "$FOOTER" <<<"$(T capture-pane -pJ -t "$pane")" || [ "$tries" -ge 100 ]; do
        sleep 0.05
        tries=$((tries + 1))
    done
    echo "$pane"
}

# The test runner may itself be inside tmux; nothing may leak from that.
unset TMUX_PANE CLAUDE_PID CLAUDE_CODE_ENTRYPOINT

T -f /dev/null new-session -d -s main -x 120 -y 40
T set -wg monitor-activity on
# tmux's own default, before the conf replaces it.
DEFAULT_BORDER_FORMAT=$(T show -gv pane-border-format)
# Stands in for tmux.conf's theme, which is set before the conf is sourced.
THEME_STATUS_RIGHT='#[fg=colour7] %H:%M #h '
T set -g status-right "$THEME_STATUS_RIGHT"
T source-file "$ROOT/tmux/agent-status.conf"
T set -g @agent_status "$SCRIPT"
# tmux.conf's own window formats, which carry the marker.
grep -E '^set -wg window-status(-current)?-format ' "$ROOT/tmux.conf" >"$WORK/formats.conf"
T source-file "$WORK/formats.conf"
TMUX="$(T display -p '#{socket_path},#{pid},0')"
export TMUX

echo "no client attached"
P=$(new_pane main)
hook "$P" prompt
check "R1: prompt with no client attached → working" working "$(state "$P")"
check "R9: goto with no client attached does nothing, without error" "|0" \
    "$(/bin/bash "$SCRIPT" goto "$P" 2>&1)|$?"

mkfifo "$WORK/control"
T -C attach -t main <"$WORK/control" >"$WORK/control.out" 2>&1 &
exec 3>"$WORK/control"
until [ -n "$(T list-clients -F x)" ]; do sleep 0.05; done
CLIENT=$(T list-clients -F '#{client_name}')
# client_pane / client_session <client>: what that client shows.
client_pane() { T list-clients -f "#{==:#{client_name},$1}" -F '#{pane_id}'; }
client_session() { T list-clients -f "#{==:#{client_name},$1}" -F '#{session_name}'; }
# nothing_messages: how many "No Claude session needs you" messages the
# control client has been shown; waits briefly for one more than $1.
nothing_messages() {
    local n tries=0
    while n=$(grep -c '^%message No Claude session needs you$' "$WORK/control.out")
        [ "$n" -le "${1:-0}" ] && [ "$tries" -lt 40 ]; do
        sleep 0.05
        tries=$((tries + 1))
    done
    echo "$n"
}

echo "R1: states"
P=$(new_pane main)
hook "$P" session-start
check "R1: session-start leaves no state" "" "$(state "$P")"
check "R1: session-start records the claude pid" "$$" "$(pid_of "$P")"
hook "$P" prompt
check "R1: prompt → working" working "$(state "$P")"
hook "$P" needs
check "R1: needs → needs" needs "$(state "$P")"
T set -g @agent_test_unfocused on
hook "$P" stop
T set -gu @agent_test_unfocused
check "R1: stop while unfocused → done" "done" "$(state "$P")"

echo "R2: leaving needs you"
P=$(new_pane main)
hook "$P" needs
hook "$P" tool-done
check "R2: needs, then tool-done → working" working "$(state "$P")"
hook "$P" needs
hook "$P" prompt
check "R2: needs, then prompt → working" working "$(state "$P")"

echo "R3: viewed"
P=$(new_pane main)
T select-window -t "$P"
hook "$P" prompt
hook "$P" stop
check "R3: stop on the active pane of the client's current window → idle" idle "$(state "$P")"
hook "$P" prompt
T set -g @agent_test_unfocused on
hook "$P" stop
T set -gu @agent_test_unfocused
check "R3: stop with @agent_test_unfocused on → done" "done" "$(state "$P")"
INACTIVE=$(T split-window -d -P -F '#{pane_id}' -t "$P")
hook "$INACTIVE" prompt
hook "$INACTIVE" stop
check "R3: stop on an inactive pane of the current window → done" "done" "$(state "$INACTIVE")"
HIDDEN=$(new_pane main)
hook "$HIDDEN" prompt
hook "$HIDDEN" stop
check "R3: stop in a window that isn't current → done" "done" "$(state "$HIDDEN")"
T new-session -d -s lonely
LONELY=$(T display -p -t lonely: '#{pane_id}')
hook "$LONELY" prompt
hook "$LONELY" stop
check "R3: stop in a session with no client → done" "done" "$(state "$LONELY")"
check "R3: seen prints nothing" "" "$(/bin/bash "$SCRIPT" seen 2>&1)"
check "R3: a done pane that is viewed turns idle on seen" idle "$(state "$P")"
check "R3: a done inactive pane stays done after seen" "done" "$(state "$INACTIVE")"
check "R3: a done pane in a window that isn't current stays done after seen" "done" "$(state "$HIDDEN")"
check "R3: a done pane in a session with no client stays done after seen" "done" "$(state "$LONELY")"

echo "R3: viewed through tmux hooks"
P=$(new_pane main)
Q=$(T split-window -d -P -F '#{pane_id}' -t "$P")
hook "$Q" prompt
T set -g @agent_test_unfocused on
hook "$Q" stop
T set -gu @agent_test_unfocused
check "R3: setup: a done pane in a window that isn't current" "done" "$(state "$Q")"
printf 'select-window -t %s\nselect-pane -t %s\n' "$Q" "$Q" >&3
tries=0
until [ "$(state "$Q")" = idle ] || [ "$tries" -ge 100 ]; do
    sleep 0.05
    tries=$((tries + 1))
done
check "R3: done pane becomes idle after only select-window and select-pane from the control client" \
    idle "$(state "$Q")"

echo "R3: goto"
P=$(new_pane main)
hook "$P" prompt
hook "$P" stop
check "R3: setup: a done pane in a window that isn't current" "done" "$(state "$P")"
check "R3: goto prints nothing" "" "$(/bin/bash "$SCRIPT" goto "$P" "$CLIENT" 2>&1)"
check "R3: done pane, then goto to it → the client shows it" "$P" "$(client_pane "$CLIENT")"
check "R3: done pane, then goto to it → idle" idle "$(state "$P")"

echo "R1: session boundaries"
P=$(new_pane main)
hook "$P" prompt
hook "$P" session-start
check "R1: session-start after a turn clears the state" "" "$(state "$P")"
hook "$P" needs
hook "$P" session-end
check "R1: session-end unsets every option" "||" \
    "$(T display -p -t "$P" '#{@agent_state}|#{@agent_pid}|#{@agent_since}')"

echo "early exit"
P=$(new_pane main)
hook "$P" prompt
T set -p -t "$P" @agent_since 1
T set -wu -t "$P" monitor-activity
hook "$P" tool-done
check "All: tool-done while working leaves @agent_since alone" 1 \
    "$(T display -p -t "$P" '#{@agent_since}')"
check "All: tool-done while working doesn't touch the window" "" \
    "$(window_opt "$P" monitor-activity)"
before=$(date +%s)
hook "$P" needs
after=$(date +%s)
since=$(T display -p -t "$P" '#{@agent_since}')
got=$since
[ "$since" -ge "$before" ] && [ "$since" -le "$after" ] && got="$before..$after"
check "All: a state change records @agent_since" "$before..$after" "$got"

echo "R13: activity monitoring"
P=$(new_pane main)
check "R13: a window without Claude keeps activity monitoring" "" "$(window_opt "$P" monitor-activity)"
hook "$P" session-start
check "R13: any hook → monitor-activity off" off "$(window_opt "$P" monitor-activity)"
Q=$(T split-window -d -P -F '#{pane_id}' -t "$P")
hook "$Q" prompt
hook "$Q" session-end
check "R13: session-end with another Claude pane in the window → still off" off \
    "$(window_opt "$P" monitor-activity)"
hook "$P" session-end
check "R13: session-end in the last Claude pane → unset" "" "$(window_opt "$P" monitor-activity)"

echo "R6: border label"
P=$(new_pane main)
Q=$(T split-window -d -P -F '#{pane_id}' -t "$P")
hook "$P" needs
check "R6: two-pane window with needs → pane-border-status top" top \
    "$(window_opt "$P" pane-border-status)"
hook "$P" tool-done
check "R6: after tool-done → unset" "" "$(window_opt "$P" pane-border-status)"
P=$(new_pane main)
hook "$P" needs
check "R6: single-pane window with needs → unset" "" "$(window_opt "$P" pane-border-status)"

echo "R10: headless sessions"
P=$(new_pane main)
hook "$P" needs CLAUDE_CODE_ENTRYPOINT=sdk-cli
check "R10: hook with CLAUDE_CODE_ENTRYPOINT=sdk-cli on a fresh pane changes nothing" "||" \
    "$(T display -p -t "$P" '#{@agent_state}|#{@agent_pid}')|$(window_opt "$P" monitor-activity)"
hook "$P" prompt
hook "$P" needs CLAUDE_CODE_ENTRYPOINT=sdk-cli CLAUDE_PID=1
check "R10: hook with CLAUDE_CODE_ENTRYPOINT=sdk-cli leaves state and pid" "working|$$" \
    "$(T display -p -t "$P" '#{@agent_state}|#{@agent_pid}')"

echo "R14: outside tmux"
P=$(new_pane main)
hook "$P" prompt
output=$(echo '{}' | env -u TMUX_PANE CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_PID=1 \
    /bin/bash "$SCRIPT" hook needs 2>&1)
check "All: hook without TMUX_PANE is silent" "" "$output"
check "R14: hook without TMUX_PANE → nothing changed" "working|$$" \
    "$(T display -p -t "$P" '#{@agent_state}|#{@agent_pid}')"
output=$(echo '{}' | env -u TMUX -u TMUX_PANE CLAUDE_CODE_ENTRYPOINT=cli \
    /bin/bash "$SCRIPT" hook needs 2>&1)
check "R14: hook with neither TMUX nor TMUX_PANE is silent" "" "$output"
hook %999 needs
check "All: hook on a pane that doesn't exist changes nothing" "working|$$" \
    "$(T display -p -t "$P" '#{@agent_state}|#{@agent_pid}')"

echo "R11: gone sessions"
# R12 (no state after a restore) is covered here: restored panes keep only
# dead PIDs, and nothing is persisted to test.
# The PID of a process that has exited. Killing a background job instead can
# hit this script's fork before it execs, which runs the EXIT trap.
DEAD=$(/bin/sh -c 'echo $$')
P=$(new_pane main)
hook "$P" needs CLAUDE_PID="$DEAD"
check "R11: setup: a Claude pane has activity monitoring off" off "$(window_opt "$P" monitor-activity)"
sweep >/dev/null
check "R11: dead claude pid, then sweep → all options unset" "||" \
    "$(T display -p -t "$P" '#{@agent_state}|#{@agent_pid}|#{@agent_since}')"
check "R11: dead claude pid, then sweep → activity monitoring restored" "" \
    "$(window_opt "$P" monitor-activity)"

echo "R2: closed dialogs"
P=$(new_pane main)
hook "$P" needs
aged "$P" 1
sweep >/dev/null
check "R2: needs set 1 s ago without the footer, then sweep → stays needs" needs "$(state "$P")"
aged "$P" 4
sweep >/dev/null
check "R2: needs 4 s old without the footer, then sweep → working" working "$(state "$P")"
P=$(dialog_pane main " Do you want to proceed?\\n ❯ 1. Yes\\n   2. No\\n\\n $FOOTER · Tab to amend")
hook "$P" needs
aged "$P" 4
sweep >/dev/null
check "R2: needs 4 s old with the footer, then sweep → stays needs" needs "$(state "$P")"
T new-session -d -s narrow -x 30 -y 10
P=$(dialog_pane narrow " Do you want to proceed?\\n 1. Yes  2. No\\n ··················· $FOOTER · Tab to amend")
check "R2: setup: the footer wraps in a 30-column pane" "30|no" \
    "$(T display -p -t "$P" '#{pane_width}')|$(grep -qF "$FOOTER" <<<"$(T capture-pane -p -t "$P")" && echo yes || echo no)"
hook "$P" needs
aged "$P" 4
sweep >/dev/null
check "R2: needs 4 s old with a wrapped footer, then sweep → stays needs" needs "$(state "$P")"

echo "R6: border label after a closed dialog"
P=$(new_pane main)
T split-window -d -t "$P"
hook "$P" needs
check "R6: setup: two-pane window with needs → pane-border-status top" top \
    "$(window_opt "$P" pane-border-status)"
aged "$P" 4
sweep >/dev/null
check "R6: needs, footer gone, sweep → border unset" "" "$(window_opt "$P" pane-border-status)"

echo "R3: missed views"
P=$(new_pane main)
T select-window -t "$P"
hook "$P" prompt
T set -g @agent_test_unfocused on
hook "$P" stop
T set -gu @agent_test_unfocused
sweep >/dev/null
check "R3: a viewed done pane turns idle on sweep" idle "$(state "$P")"

echo "R5: status counts"
clear_states
check "R5: sweep with no needs and no done prints nothing" "" "$(sweep)"
A=$(new_pane main)
B=$(new_pane main)
hook "$A" needs
hook "$B" needs
check "R5: sweep with 2 needs" "#[fg=colour1]! 2 " "$(sweep)"
C=$(new_pane main)
hook "$C" prompt
hook "$C" stop
check "R5: sweep with 2 needs and 1 done" "#[fg=colour1]! 2 #[fg=colour2]✓ 1 " "$(sweep)"
hook "$A" tool-done
hook "$B" tool-done
check "R5: sweep with 1 done" "#[fg=colour2]✓ 1 " "$(sweep)"

echo "R5: status-right wiring"
check "R5: show -gv status-right holds the sweep call followed by the theme value" \
    "#(#{@agent_status} sweep)#{E:@agent_theme_status_right}|$THEME_STATUS_RIGHT" \
    "$(T show -gv status-right)|$(T show -gv @agent_theme_status_right)"

echo "R6: border format"
P=$(new_pane main)
Q=$(T split-window -d -P -F '#{pane_id}' -t "$P")
hook "$P" needs
hook "$Q" prompt
check "R6: pane-border-format for a needs pane → needs input" "#[fg=colour1,bold] needs input " \
    "$(T display -p -t "$P" '#{E:pane-border-format}')"
for mouse in off on; do
    T set -g mouse "$mouse"
    check "R6: pane-border-format for a working pane (mouse $mouse) → tmux's default" \
        "$(T display -p -t "$Q" "$DEFAULT_BORDER_FORMAT")" \
        "$(T display -p -t "$Q" '#{E:pane-border-format}')"
done
T set -gu mouse

echo "R4: window markers"
# marked_window <name> <state>...: a window with one pane per state; prints
# its id. A state of "-" leaves that pane without one.
marked_window() {
    local name="$1" pane first=1 st
    shift
    for st in "$@"; do
        if [ "$first" = 1 ]; then
            pane=$(T new-window -d -n "$name" -P -F '#{pane_id}' -t main:)
            first=0
        else
            pane=$(T split-window -d -P -F '#{pane_id}' -t "$pane")
        fi
        [ "$st" = - ] && continue
        T set -p -t "$pane" @agent_state "$st" \; set -p -t "$pane" @agent_since "$(date +%s)"
    done
    T display -p -t "$pane" '#{window_id}'
}
NEEDS=' #[fg=colour1]!'
DONE=' #[fg=colour2]✓'
# The theme's Powerline separators, U+E0B0 and U+E0B1.
ARROW=$'\xee\x82\xb0'
THIN=$'\xee\x82\xb1'
for case in "needs|needs|$NEEDS" "two-needs|needs needs|$NEEDS" "done|done|$DONE" \
    "both|needs done working|$NEEDS$DONE" "neither|working idle -|"; do
    IFS='|' read -r name states marker <<<"$case"
    # shellcheck disable=SC2086 # states is a word list
    W=$(marked_window "$name" $states)
    I=$(T display -p -t "$W" '#{window_index}')
    check "R4: window-status-format, $name" \
        "#[fg=colour10,bg=colour0] $I $THIN#[fg=colour10,bg=colour0] $name$marker#[fg=colour10,bg=colour0] " \
        "$(T display -p -t "$W" '#{E:window-status-format}')"
    check "R4: window-status-current-format, $name" \
        "#[fg=colour0,bg=colour11,nobold,nounderscore,noitalics]$ARROW#[fg=colour7,bg=colour11] $I $THIN#[fg=colour7,bg=colour11] $name$marker#[fg=colour7,bg=colour11] #[fg=colour11,bg=colour0,nobold,nounderscore,noitalics]$ARROW" \
        "$(T display -p -t "$W" '#{E:window-status-current-format}')"
done

echo "R7: attention list"
clear_states
C=$(T new-window -d -P -F '#{pane_id}' -t main: -n wc)
A=$(T new-window -d -P -F '#{pane_id}' -t main: -n wa)
B=$(T new-window -d -P -F '#{pane_id}' -t main: -n wb)
hook "$C" prompt
hook "$C" stop
hook "$A" needs
hook "$B" needs
aged "$C" 30
aged "$A" 20
aged "$B" 10
check "R7: list with A, B needs (A older) and C done → A, B, C" \
    "$A needs main:wa|$B needs main:wb|$C done main:wc" \
    "$(/bin/bash "$SCRIPT" list | paste -sd '|' -)"
T set -p -t "$B" @agent_since "$(T display -p -t "$A" '#{@agent_since}')"
check "R7: list breaks a tie on the numeric pane id" "$A|$B" \
    "$(/bin/bash "$SCRIPT" list | head -2 | cut -d' ' -f1 | paste -sd '|' -)"

echo "R7: next"
# next_from <pane>: presses prefix + a with <pane> current; prints the pane
# the client shows afterwards.
next_from() {
    /bin/bash "$SCRIPT" next "$CLIENT" "$1"
    client_pane "$CLIENT"
}
P=$(new_pane main)
visits=$(next_from "$P")
visits="$visits $(next_from "$visits")"
visits="$visits $(next_from "${visits##* }")"
check "R7: repeated next from a non-listed pane visits A, B, C" "$A $B $C" "$visits"
check "R7: setup: visiting the done pane C made it idle" idle "$(state "$C")"
check "R7: next from C once it is idle → back to A" "$A" "$(next_from "$C")"
clear_states
hook "$A" needs
/bin/bash "$SCRIPT" goto "$A" "$CLIENT"
shown=$(nothing_messages)
check "R7: next from the only listed pane → pane unchanged" "$A" "$(next_from "$A")"
check "R7: next from the only listed pane shows the message" $((shown + 1)) "$(nothing_messages "$shown")"
clear_states
check "R7: next with an empty list → pane unchanged, nothing printed (/bin/bash)" "$A" "$(next_from "$A" 2>&1)"
check "R7: next with an empty list shows the message" $((shown + 2)) "$(nothing_messages $((shown + 1)))"
T new-session -d -s elsewhere
X=$(new_pane elsewhere)
hook "$X" needs
check "R7: next to a pane in another session → the client switches session" "elsewhere|$X" \
    "$(next_from "$A" >/dev/null; client_session "$CLIENT")|$(client_pane "$CLIENT")"

echo "R8: picker"
clear_states
hook "$A" needs
T rename-window -t "$C" "a#b'c"
hook "$C" prompt
hook "$C" stop
aged "$C" 30
aged "$A" 20
menu=$(AGENT_STATUS_DRY_RUN=1 /bin/bash "$SCRIPT" menu "$CLIENT" 2>&1)
# The dry run prints the command line shell-quoted; eval splits it into argv.
eval "set -- $menu"
check "R8: dry-run menu has one item (label, key, command) per list entry" 9 "$#"
# Padding keeps the checks below from tripping set -u when items are missing.
set -- "$@" "" "" "" "" "" "" "" "" ""
check "R8: dry-run menu targets the client" "display-menu -c $CLIENT" "$1 $2 $3"
check "R8: needs item → label ! session:window, goto command" \
    "! main:wa||run-shell -b '\"$SCRIPT\" goto $A $CLIENT'" "$4|$5|$6"
check "R8: done item → label ✓ session:window with # escaped, goto command" \
    "✓ main:a##b'c||run-shell -b '\"$SCRIPT\" goto $C $CLIENT'" "$7|$8|$9"
check "R8: a window named a#b'c gives a label that shows the name literally" \
    "✓ main:a#b'c" "$(T display -p "$7")"
for item in "$6" "$9"; do
    printf '%s\n' "$item" >"$WORK/item.conf"
    check "R8: item command parses on the server: $item" 0 \
        "$(T source-file -n "$WORK/item.conf" 2>&1; echo $?)"
done
T source-file "$WORK/item.conf"
tries=0
until [ "$(client_pane "$CLIENT")" = "$C" ] || [ "$tries" -ge 100 ]; do
    sleep 0.05
    tries=$((tries + 1))
done
check "R8: running the done item's command shows that pane" "$C" "$(client_pane "$CLIENT")"
clear_states
check "R8: dry-run menu with an empty list prints nothing" "" \
    "$(AGENT_STATUS_DRY_RUN=1 /bin/bash "$SCRIPT" menu "$CLIENT" 2>&1)"
check "R8: menu with an empty list shows the message" $((shown + 3)) "$(nothing_messages $((shown + 2)))"

echo "R8: keys"
check "R7: list-keys -T prefix a shows next" \
    'bind-key  -T prefix a run-shell -b "#{@agent_status} next \"#{client_name}\" \"#{pane_id}\""' \
    "$(T list-keys -T prefix a 2>&1)"
check "R8: list-keys -T prefix A shows menu" \
    'bind-key  -T prefix A run-shell -b "#{@agent_status} menu \"#{client_name}\""' \
    "$(T list-keys -T prefix A 2>&1)"
check "R8: the keys carry their notes" \
    "C-b a Next Claude session needing me|C-b A Pick a Claude session needing me" \
    "$(T list-keys -N -T prefix a 2>&1)|$(T list-keys -N -T prefix A 2>&1)"

echo "R9: goto without a client"
# client_activity has 1 s resolution and only key input moves it, so the
# second client attaches and the keys are sent a second apart.
T new-session -d -s second
mkfifo "$WORK/control2"
T -C attach -t second <"$WORK/control2" >/dev/null 2>&1 &
exec 4>"$WORK/control2"
until [ "$(T list-clients -F x | wc -l)" -eq 2 ]; do sleep 0.05; done
CLIENT2=$(T list-clients -t second -F '#{client_name}')
T new-session -d -s target
P=$(new_pane target)
for case in "$CLIENT $CLIENT2 second" "$CLIENT2 $CLIENT main"; do
    read -r recent other other_session <<<"$case"
    T switch-client -c "$CLIENT" -t main \; switch-client -c "$CLIENT2" -t second
    sleep 1.1
    T send-keys -K -c "$recent" F12
    /bin/bash "$SCRIPT" goto "$P"
    check "R9: goto <pane> without a client moves only the most recently active client" \
        "$P|$other_session" \
        "$(client_pane "$recent")|$(client_session "$other")"
done

if [ "$FAILURES" -eq 0 ]; then
    echo "all passed"
else
    echo "$FAILURES failed"
    exit 1
fi
