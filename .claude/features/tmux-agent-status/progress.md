# tmux-agent-status: progress

## 01-hook-state: Claude Code hook events set each tmux pane's agent state, proven against a private tmux server (2026-12-10)

Fixed the flaky test that blocked the last attempt. The '@agent_since' check now takes the time before and after the hook runs and passes if the recorded value falls between them, so a clock tick during the hook no longer fails it. Following the reviewer's first note, I added a case that runs the hook on a pane that doesn't exist (%999). It checks that the hook prints nothing and changes no state. That silence check still can't fail on its own, because the script hides tmux's error output and main() also discards the hook's output. What the case does prove is that a bad pane leaves state alone. I left the client-refresh assertion (the reviewer's second note) to a later task. The full suite passed 40 runs in a row with no failures, shellcheck is clean, and every acceptance command passes. The change is one new commit, b3e2bc6; earlier commits are unchanged.

Learnings:
- tests/agent-status.sh: don't compare timestamps to a `date +%s` taken after the action. Take the time before and after, and check the value falls in between.
- Hook silence is enforced in two places: the t() wrapper discards tmux's error output, and main() sends cmd_hook's output to /dev/null. So the 'All: ... is silent' checks only catch bash syntax errors and output from the script itself.
- The tests use labels 'R<n>: ...' and 'All: ...'. The hook() helper in tests adds a silence check to every hook call.

Follow-ups:
- Add a test that `seen` and state-changing hooks refresh clients, for example by checking that the control-mode client receives a %-notification line. The spec doesn't list this as a case yet.

## 02-sweep: agent-status sweep repairs stale and closed-dialog states and prints the attention counts (2026-12-10)

I added `agent-status sweep` to tmux/scripts/agent-status, covering steps 1–5 of the spec, in three commits (0c27bde, 90f37bc, 836ebbe). All acceptance commands pass: the test suite passed 10 runs in a row and shellcheck is clean.

What the sweep does:
- **Step 1:** clears all three options on any pane whose `@agent_pid` fails `kill -0`.
- **Step 2:** turns a `needs` pane whose `@agent_since` is at least 3 s old into `working` if the dialog footer isn't on screen. It reads the screen with `capture-pane -pJ` and looks at the last 5 non-empty lines. The footer text lives in the one constant `AGENT_DIALOG_FOOTER`.
- **Step 3:** runs `seen` without refreshing clients.
- **Step 4:** runs `sync_window` on each window that had a Claude pane before step 1 cleared it, or whose pane border is set.
- **Step 5:** prints the counts as `#[fg=colour1]! N #[fg=colour2]✓ M ` (each part only when non-zero), or nothing.

Tests added to tests/agent-status.sh:
- **R2:** needs 1 s old stays needs; 4 s old with no footer becomes working; 4 s old with the footer stays needs; the same in a 30-column pane where the footer wraps. A setup check confirms the footer really is split without `-J`. Ages are set by backdating `@agent_since`, with no sleeps.
- **R5:** sweep output for 0/0, 2 needs, both, and 1 done.
- **R6:** needs, footer gone, sweep → border unset.
- **R11:** a dead PID, then sweep → all options unset and activity monitoring restored, with a comment that this also covers R12.
- **R3 (extra):** a viewed `done` pane turns idle on sweep, so step 3 has a test.

I also checked that the tests can fail: with a wrong footer constant, without `-J`, or with no grace period / a 50-line window, the matching cases fail.

Two choices to know about:
- **Finding windows with a border set:** the sweep treats a window whose effective `pane-border-status` is `top` as set at window level. That holds because only `sync_window` sets it and the global default is off. Checking each window with `show -w` would cost one tmux call per window instead.
- **A `needs` pane with no `@agent_pid`** still gets the dialog check. This case has no test.

Learnings:
- tests/agent-status.sh: never `cmd &` then `kill $!` right away. The kill can land on the test script's own fork before it starts `cmd`, and that fork runs the EXIT trap, which kills the test server. To get a dead PID, use `$(/bin/sh -c 'echo $$')`.
- tests/agent-status.sh has helpers `sweep`, `aged <pane> <secs>` (backdates @agent_since) and `dialog_pane <session> <text>` (a window that prints <text> with printf %b and waits until the footer is drawn). FOOTER holds 'Esc to cancel'.
- `new-session -d -x 30 -y 10` gives a 30-column pane even with no client attached, which is useful for wrap tests.
- The sweep counts states across every pane on the server, so count tests reset all @agent_state first (see the R5 section).
- In the script, the internal mark_seen marks viewed panes without refreshing; cmd_seen adds the refresh. sweep calls mark_seen.

Follow-ups:
- Every worktree runs tests/agent-status.sh on the same socket (`-L agent-status-test`), and each run's cleanup kills that server. Concurrent runs, such as parallel pipeline workers, can therefore kill each other's server. Fix: use `agent-status-test-$$` and update the spec's wording.
- There's no test for the sweep's dialog check on a `needs` pane that has no @agent_pid (the hook runs without CLAUDE_PID).

## 03-conf: tmux/agent-status.conf renders markers, border label and counts and marks panes viewed on selection (2026-12-10)

I added tmux/agent-status.conf following the spec, except the two key bindings, which belong to task 04. All acceptance commands pass, and the full suite passed 15 runs in a row. Everything is in one commit, 556410b.

What the conf contains:
- A header saying only a full tmux.conf reload is supported.
- @agent_status set to ~/.config/tmux/scripts/agent-status.
- @agent_window_marker, which matches the panes' states joined into one string (#{m:*needs*,#{P:#{@agent_state} }}) and the same for done.
- pane-border-format: "needs input" for a needs pane, otherwise tmux 3.8's default copied verbatim. I checked it against `show -gv pane-border-format` on a fresh server.
- The two-step status-right: @agent_theme_status_right, then the #() sweep prefix.
- Five `set-hook -g` hooks that run `#{@agent_status} seen` in the background.

tmux.conf is unchanged.

Test changes:
- The harness reads tmux's default border format first, sets a sample theme status-right, sources the conf, then sets @agent_status to the repo's script.
- R3: a done pane becomes idle after select-window and select-pane are sent through the control client's FIFO. The test polls for up to 5 s. With the set-hook lines removed, this case fails.
- R5: status-right holds the sweep call followed by the theme value, and @agent_theme_status_right still equals the sample theme string.
- R6: a needs pane renders `#[fg=colour1,bold] needs input `. A working pane renders the same as tmux's own default format, with mouse both off and on. While writing the tests I also rendered the window marker by hand for none, two needs, done, and both; task 04 adds the real R4 tests for it.

Learnings:
- tests/agent-status.sh: the conf is sourced right after the server starts, so every later select-window, select-pane or focus change starts an async `seen`. 15 runs passed with no flakes, but a new case that expects `done` on a viewed pane could race with it.
- tests/agent-status.sh: send commands as the control client with `printf '...\n' >&3`. The FIFO's write end is open on fd 3.
- tests/agent-status.sh has DEFAULT_BORDER_FORMAT (tmux's own default, read before sourcing) and THEME_STATUS_RIGHT (the sample theme value set before sourcing).
- Writing `#[fg=colour1#,bold]` inside a #{?...} branch renders as `#[fg=colour1,bold]` in display -p output.
- In the conf, set-hook commands use `'run-shell -b "#{@agent_status} seen"'`. The path has a leading ~, which sh expands because it isn't quoted.

Follow-ups:
- Every worktree runs tests/agent-status.sh on the same socket name (agent-status-test), so parallel pipeline runs can kill each other's server. This was flagged in 02 and is still open.

## 04-navigation: prefix+a cycles to and prefix+A picks the Claude sessions needing attention, across tmux sessions (2026-12-10)

Added list, next, menu and goto to tmux/scripts/agent-status and bound prefix+a / prefix+A in tmux/agent-status.conf. Test-first in six commits (49b7a20..94bd45f): R3 goto→idle; R7 list order, tie-break, next cycling A,B,C→A, only-listed and empty list leave the pane unchanged and show 'No Claude session needs you' (checked via the control client's %message output), switching session across tmux sessions; R8 dry-run menu items/labels/goto commands, a#b'c label renders literally, each item command parses via source-file -n, running an item moves the client, empty-list menu, list-keys for a and A with notes; R9 goto with no client is a silent no-op, and without a client arg picks the most recently active of two clients. All acceptance commands pass; the suite passed 6 consecutive runs. Note: commit 1acfbd1 had a failing R9 check (fixed forward in 0a157e0).

Learnings:
- tmux 3.8: `display -p -c <client> FMT` does NOT scope formats to that client's session; use `list-clients -f "#{==:#{client_name},X}" -F ...` (helpers client_pane / client_session in tests/agent-status.sh).
- client_activity has 1 s resolution and control-mode commands don't update it; `send-keys -K -c <client> F12` does. Space bumps >1 s apart.
- The harness control client's output now goes to $WORK/control.out; display-message to it appears as `%message <text>` lines (helper nothing_messages counts them).
- menu's AGENT_STATUS_DRY_RUN output is the display-menu argv printed with printf %q; tests split it with `eval "set -- $menu"`.
- tests/agent-status.sh has clear_states (unsets every pane's state), CLIENT (the control client's name), and a second control client CLIENT2 on fd 4 attached in the R9 section at the end.
- Gate commits on the test output (`tail -1 | grep 'all passed'`), not only on shellcheck: the script exits 1 but a pipeline to grep hides it.

Follow-ups:
- Concurrent runs of tests/agent-status.sh share the socket name agent-status-test and can kill each other's server (open since 02).
- No test presses prefix+a itself (e.g. `send-keys -K -c <client> C-b a`) to cover run-shell's #{client_name}/#{pane_id} expansion end to end.
- The menu item's script path is double-quoted inside tmux single quotes; a path containing a quote or # would break it. The installed path is safe.
