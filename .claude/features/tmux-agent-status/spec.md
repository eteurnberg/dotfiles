---
status: approved
---

# Claude session status in tmux: spec

Brief: [feature.md](feature.md)

## Approach

A single bash script, `tmux/scripts/agent-status`, holds all of the logic. It
is the only place that knows what the states mean. Three callers use it:

- **Claude Code hooks** call `agent-status hook <event>`. The hook records the
  pane's state as tmux pane options. Wiring the hooks in is pitstop's part, in
  [pitstop-handoff.md](pitstop-handoff.md).
- **tmux** calls `agent-status sweep` from `status-right` every
  `status-interval` (5 s). The sweep repairs what hooks can't report, and
  prints the counts. tmux also calls `agent-status seen` from its focus and
  selection hooks.
- **Keys and the notification click** call `agent-status next`, `menu` and
  `goto`.

tmux renders the state itself. Window markers and the border label are format
strings that read the pane options, so they need no script call when tmux
redraws.

Most of the tmux side lives in a new `tmux/agent-status.conf`: options,
hooks, keys, the border format and the `status-right` prefix. `tmux.conf`
gains a `source-file -q` line after its theme section.

The one exception is the window marker. It goes straight into the two theme
lines in `tmux.conf`, because tmux can't splice into the middle of an
existing format. Tests load `agent-status.conf` plus those two lines, taken
from `tmux.conf` itself, so everything visible is under test and tpm,
resurrect and continuum never load.

The feature relies on tmux 3.8, which is what's installed. `tmux.conf`'s
header comment and the README say so.

### Facts this design rests on

These were measured on 2026-12-09/10 against Claude Code 2.1.332 and tmux 3.8,
and checked against the hooks docs.

| Fact | Consequence |
|---|---|
| Hooks fire in `claude -p`. Their environment has `CLAUDE_CODE_ENTRYPOINT=sdk-cli`. Interactive sessions have `cli` | Requirement 10 is met by the script ignoring every event whose entrypoint isn't `cli`. No `bin/pitstop` change is needed |
| Hooks run with `TMUX_PANE` and `CLAUDE_PID` (the claude process) in the environment | The script needs nothing from the stdin payload |
| Hook stdout for `SessionStart`, `UserPromptSubmit` and `PermissionRequest` is read by Claude Code | `hook` must print nothing |
| A permission or AskUserQuestion dialog fires `PreToolUse`, then `PermissionRequest` *before the dialog is drawn*. `Notification(permission_prompt)` follows about 6 s later | `PermissionRequest` sets *needs you*. The dialog check needs a grace period |
| Approving fires nothing until the tool finishes (`PostToolUse`). Approval writes nothing to the transcript either | Only the screen shows that a dialog has closed |
| Deny (Esc), dismissing AskUserQuestion, and interrupting fire **no** hook. `Stop` doesn't fire on interrupt | Same |
| `PostToolUseFailure` doesn't fire on a cancelled tool. `PermissionDenied` is for auto mode only. `ElicitationResult` covers MCP only | There is no hook to fill these gaps |
| Every Claude dialog's footer contains `Esc to cancel` | The sweep checks for it. See [Dialog check](#dialog-check) |
| `SessionStart` also fires with source `compact`, after auto-compaction | The handoff wires it with matcher `startup\|resume\|clear` only |
| Killing a pane fires `SessionEnd`, but `kill -9` fires nothing | The sweep checks that the PID is alive |
| tmux 3.8 has `client-focus-in`, `pane-focus-in`, `session-window-changed`, `window-pane-changed` and `client-session-changed` hooks | These are the triggers for "viewed" |
| tmux sets `focused` in `#{client_flags}` on attach, and clears it only on a focus-out from the terminal. Control-mode clients are always `focused` | The flag is the source of truth for focus. A terminal without focus reporting stays focused, which is the brief's fallback |
| `refresh-client -S` re-runs `status-right` `#()` jobs at once | A hook's refresh also runs a sweep. That's harmless given the grace period and the early exit |

## Changes

### Pane options (the data)

All state is kept in pane user options. Nothing is written to disk, so a tmux
restart or a resurrect restore starts clean. Resurrect doesn't save user
options.

| Option | Value | Set by |
|---|---|---|
| `@agent_pid` | PID of the interactive claude process in the pane | any hook event |
| `@agent_state` | `working`, `needs`, `done` or `idle`. Unset means no state | hook events, sweep, `seen` |
| `@agent_since` | Epoch seconds when `@agent_state` last changed value | whenever `@agent_state` changes |

### `tmux/scripts/agent-status`

The script is bash 3.2, like `install.sh`, with `#!/usr/bin/env bash` and
`set -u`. Empty arrays are guarded, because `"${arr[@]}"` on an empty array
trips `set -u` in 3.2. The tests run it under `/bin/bash`, including with an
empty list. It runs `tmux`
against whichever server `$TMUX` names. That's how tests aim it at a private
server. With `$TMUX` unset, for example from the notification's click
action, it uses the default server.

Every subcommand exits 0. `hook` prints nothing on stdout or stderr. The other
subcommands print only what's documented below. The script commits with its
executable bit set.

Test-only controls, inert unless set and left out of the README:
- The global option `@agent_test_unfocused on` makes `is_viewed` treat every
  client as unfocused.
- The variable `AGENT_STATUS_DRY_RUN=1` makes `menu` print the
  `display-menu` command line on stdout instead of running it.

The script refers to itself as `$0` wherever it builds a command, for example
in menu items. It prepends `/opt/homebrew/bin:/usr/local/bin` to `PATH`,
because the notification's click action runs it with a minimal environment.

#### `agent-status hook <event>`

This drains stdin. It returns at once unless `TMUX_PANE` is set and
`CLAUDE_CODE_ENTRYPOINT` is `cli` (requirements 10 and 14). Then, for pane
`$TMUX_PANE`:

| `<event>` | Hook it's wired to | New state |
|---|---|---|
| `session-start` | `SessionStart` (startup, resume, clear) | Unset |
| `prompt` | `UserPromptSubmit` | `working` |
| `needs` | `PermissionRequest`, plus `Notification` matching `permission_prompt\|elicitation_dialog\|elicitation_url_dialog` | `needs` |
| `tool-done` | `PostToolUse` | `working` |
| `stop` | `Stop` | `idle` if the pane is viewed, else `done` |
| `session-end` | `SessionEnd` | Unset all three options |

Every event except `session-end` also sets `@agent_pid` from `CLAUDE_PID`.
That covers sessions that were already running when the hooks were installed.

**Early exit:** the hook first reads the pane's `@agent_state` and
`@agent_pid` in one `display -p`. If neither would change, it stops there. That
makes the common case, `tool-done` while already `working`, cost one bash
start and one tmux call. Otherwise it writes the options, runs `sync_window`
for the pane's window, and runs `refresh-client -S -t <client>` for each
attached client. With no client attached, there's nothing to refresh and
nothing is printed.

#### `sync_window <window>`

This is an internal function, called after every hook-driven change and for
every relevant window on each sweep.

- **Activity monitoring (requirement 13):** if any pane in the window has
  `@agent_pid`, set `monitor-activity off` on the window. Otherwise unset it
  (`set -wu`), which restores the global `on`.
- **Border label (requirement 6):** if the window has more than one pane and
  one of them is `needs`, set `pane-border-status top` on the window.
  Otherwise unset it.

#### `is_viewed <pane>`

A pane is viewed when all of these hold:
- it is its window's active pane
- the window is its session's current window
- some client attached to that session has `focused` in `#{client_flags}`
- `@agent_test_unfocused` isn't `on`

#### `agent-status seen`

For every pane with state `done` that `is_viewed`, set the state to `idle`.
If it changed anything, it refreshes every attached client's status line, the
same way `hook` does. It's called from the tmux hooks listed below, and by
`goto` and `sweep`. When `sweep` calls it, it doesn't refresh, because the
sweep's own output is about to be drawn.

#### `agent-status sweep`

It runs from `status-right` every 5 s, and prints the counts.

1. **Gone sessions (requirement 11):** for every pane with `@agent_pid`, if
   that PID isn't alive (`kill -0`), unset all three options.
2. <a id="dialog-check"></a>**Closed dialogs (requirement 2):** for every
   `needs` pane whose `@agent_since` is at least 3 s old, capture the visible
   screen with wrapped lines joined (`capture-pane -pJ`), and keep the last 5
   non-empty lines. That's where Claude draws a dialog's footer, with room for
   the status line below it. If
   `AGENT_DIALOG_FOOTER` (`Esc to cancel`) isn't there, set the state to
   `working`.
   - The 3 s grace period covers the gap between `PermissionRequest` and the
     dialog being drawn.
   - *working* isn't displayed, so a pane whose dialog was denied shows
     nothing until its next hook event. That's correct, because I just
     answered it.
3. **Missed views (requirement 3):** run `seen`.
4. **Windows:** run `sync_window` for every window that has a pane with
   `@agent_pid`, or has `pane-border-status` set at window level. That covers
   denied dialogs, split or killed panes, and sessions that have gone.
5. **Counts (requirement 5):** print `#[fg=colour1]! N` for N `needs` panes
   and `#[fg=colour2]✓ M` for M `done` panes, each only when non-zero,
   separated by a space and followed by a trailing space. Print nothing when
   both are zero.

#### `agent-status list`

Prints the attention list, one line per pane: `<pane_id> <state> <session>:<window_name>`.
It holds every `needs` pane, oldest `@agent_since` first, then every `done`
pane, oldest first (requirement 7). Ties break on the numeric pane id, so the
cycle is stable. `next` and `menu` both read it.

#### `agent-status next <client> <current_pane>`

- If `<current_pane>` is in the list, go to the entry after it, wrapping round.
  Otherwise go to the first entry.
- If the list is empty, or holds only `<current_pane>`, run
  `display-message -c <client> "No Claude session needs you"` and don't move.

#### `agent-status menu <client>`

Builds a `display-menu -c <client>` with one item per list entry, labelled
`! session:window` for `needs` or `✓ session:window` for `done`. `#` in
names is escaped as `##`, so the label isn't format-expanded. Each item runs
`"$0" goto <pane> <client>`, with the path quoted. Only the pane id and client name go into that
command, never the names. If the list is empty, it shows the same message
as `next` (requirement 8).

#### `agent-status goto <pane> [<client>]`

If no client is given, it uses the most recently active one (highest
`#{client_activity}`). If no client is attached, it does nothing. Otherwise it
runs these, then `seen`, so a `done` pane turns `idle` without waiting on the
async tmux hooks:

```sh
switch-client -c <client> -t <pane>
select-window -t <pane>
select-pane -t <pane>
```

`next`, `menu` and the notification click all use it (requirements 7, 8
and 9).

### `tmux/agent-status.conf`

`tmux.conf` sources it with `source-file -q ~/.config/tmux/agent-status.conf`,
right after the theme section and before the keybinds. Re-sourcing
`tmux.conf` sets the theme first, so the prepends below don't stack up.

- **Script path:** `@agent_status` is set to
  `~/.config/tmux/scripts/agent-status`. Hooks, keys and `status-right` call
  `#{@agent_status}`, which is expanded when they run. Tests set it to the
  repo's script after sourcing.
- **Status line (requirement 5):** this prepends the counts to the theme's
  `status-right`, in two steps:

  ```tmux
  set -gF @agent_theme_status_right "#{status-right}"
  set -g status-right "#(#{@agent_status} sweep)#{E:@agent_theme_status_right}"
  ```

  A single `set -gF` doesn't work, because it would run the `#()` job at set
  time. Re-sourcing `agent-status.conf` on its own would capture the already
  prefixed value and stack it. Only a full `tmux.conf` reload, `prefix + r`,
  is supported, and the conf's header says so.
- **Window marker (requirement 4):** the conf defines
  `@agent_window_marker`, a format that
  yields ` #[fg=colour1]!` when any pane in the window is `needs`, and
  ` #[fg=colour2]✓` when any is `done`. Both show if both are true, each only
  once however many panes match.
  - It matches on the panes' concatenated states, e.g.
    `#{?#{m:*needs*,#{P:#{@agent_state} }}, #[fg=colour1]!,}`.
  - `tmux.conf`'s theme lines for `window-status-format` and
    `window-status-current-format` gain `#{E:@agent_window_marker}` directly
    after `#W`, before the space and closing style.
  - After the marker, they restore `#[fg=colour10,bg=colour0]` in
    `window-status-format`, and `#[fg=colour7,bg=colour11]` in
    `window-status-current-format`.
  - Without the conf, the option is unset and the marker renders empty.
  - `set -wgF` with a splice was turned down: `-F` expands the marker once, at
    set time.
- **Border label (requirement 6):** `pane-border-format` becomes
  `#{?#{==:#{@agent_state},needs},#[fg=colour1#,bold] needs input ,<default>}`.
  `<default>` is tmux 3.8's default format, copied verbatim:

  ```text
  #{?pane_active,#[reverse],}#{pane_index}#[default] "#{pane_title}"#{?#{mouse},#[align=right]#[range=control|7][#{?#{pane_floating_flag},t,f}]#[norange]#[range=control|8][#{?#{window_zoomed_flag},u,z}]#[norange]#[range=control|9][x]#[norange],}
  ```

  It only shows where `sync_window` has turned on `pane-border-status`.
- **Viewed hooks (requirement 3):** `client-focus-in`, `pane-focus-in`,
  `session-window-changed`, `window-pane-changed` and `client-session-changed`
  each run `run-shell -b '#{@agent_status} seen'`. Each is set with
  `set-hook -g`. None of these hooks is set anywhere else today.
- **Keys:**
  - `prefix + a` runs
    `run-shell -b '#{@agent_status} next "#{client_name}" "#{pane_id}"'`, with
    the note "Next Claude session needing me".
  - `prefix + A` runs
    `run-shell -b '#{@agent_status} menu "#{client_name}"'`, with the note
    "Pick a Claude session needing me".

  Neither key is bound today.

### `install.sh`

`step_symlinks` links two more paths, next to `tmux/layouts`:
- `tmux/scripts` to `~/.config/tmux/scripts`
- `tmux/agent-status.conf` to `~/.config/tmux/agent-status.conf`

### `tmux.conf` and `README.md`

- **`tmux.conf`:**
  - `source-file -q ~/.config/tmux/agent-status.conf` after the theme. `-q`
    keeps start-up quiet before `install.sh` has linked the file.
  - the marker in the two window formats
  - the header comment's minimum version moves to 3.8
- **`README.md`:**
  - the tmux section's minimum version moves to 3.8
  - the table gains the two keys
  - a short paragraph says what the markers and counts mean, that the Claude
    Code side is wired in pitstop, and how to run `tests/agent-status.sh`

### Pitstop

The changes in the pitstop repo are in [pitstop-handoff.md](pitstop-handoff.md):
the hook wiring, and `notify.sh`'s click calling `agent-status goto`. They're
made by hand after merge, not as tasks.

## Requirements covered

| Requirement | Where |
|---|---|
| 1. Four states, none before the first event | [Pane options](#pane-options-the-data), `hook` (`session-start` unsets the state). An interrupted turn fires no `Stop`, so it stays *working* (not shown) rather than *done*. That's accepted: I interrupted it, so it doesn't need my attention |
| 2. Leaving *needs you* | `hook` (`prompt`, `tool-done`), `sweep` step 2. The known limitation is now bounded to about 8–10 s |
| 3. Viewed: done → idle, finished while viewed → idle, unattached stays done, focus fallback | `is_viewed`, `seen`, `hook stop`, `goto`, viewed hooks. The fallback comes from the `focused` flag's semantics |
| 4. Window markers | `@agent_window_marker` in `agent-status.conf` |
| 5. Status counts | `sweep` step 5, `status-right` in `agent-status.conf` |
| 6. Border label in multi-pane windows | `sync_window`, `pane-border-format` |
| 7. Jump key, order, cycling, cross-session, empty message | `list`, `next`, `goto`, `prefix + a` |
| 8. Picker | `menu`, `prefix + A` |
| 9. Notification click | `goto` with no client, on the default server. Wiring is in the handoff |
| 10. Headless sessions never change state | `hook` entrypoint guard |
| 11. Stale state cleared within 5 s | `sweep` steps 1 and 4 |
| 12. No state after restore | Options are memory-only. `sweep` step 1 also clears restored panes, because their PIDs are dead |
| 13. No activity flag in Claude windows | `sync_window` |
| 14. Outside tmux, unchanged | `hook` exits on missing `TMUX_PANE`. `notify.sh` keeps its non-tmux path |
| 15. No change made in pitstop by this feature | The handoff, with its live checks |

## Testing

**One seam:** `tests/agent-status.sh`, a plain bash test script in the style
of pitstop's `tests/guard-bash.sh`. It prints `ok`/`FAIL` per case and exits
non-zero on any failure.

The setup:
- It starts a private server with `tmux -L agent-status-test -f /dev/null`.
- It sources only `tmux/agent-status.conf`, then sets `@agent_status` to the
  repo's script.
- From task 4 on, it also applies the `window-status-format` and
  `window-status-current-format` lines, taken from `tmux.conf` with `grep`.
- It points the script at the server through `$TMUX`.
- A control-mode client (`tmux -L … -C attach`, kept open on a FIFO) acts as
  the attached, focused client. `@agent_test_unfocused on` stands in for an
  unfocused terminal.
- The server is killed on exit.

It drives `tmux/scripts/agent-status` as hooks and keys would. It then asserts
on pane and window options, on `display -p` renderings of the formats, and on
the script's output. It never touches the default tmux server.

- **What it catches:**
  - every state transition, the early exit, and silent output
  - the headless and non-tmux guards
  - viewed and not-viewed handling
  - sweep cleanup, the grace period and dialog detection
  - the list's order and cycling, the menu items, and `goto` across sessions
  - the rendered window marker, `status-right` and border format
  - the border and activity toggles
- **What it misses:**
  - real Claude Code event timing and payloads
  - whether `Esc to cancel` is still the footer in future Claude Code
    versions
  - real terminal focus changes
  - colours as rendered, and the `#()` output in the drawn status line
    (`display -p` doesn't run `#()` jobs, so the tests assert the sweep's
    output and the `status-right` wiring separately)
  - the notification click

  The handoff's live checks cover these.

How each requirement is verified:

| Req | Test cases |
|---|---|
| 1 | `session-start` leaves no state. `prompt` → working. `needs` → needs. `stop` while unfocused → done |
| 2 | Needs, then `tool-done` → working. Needs, then `prompt` → working. Needs set 1 s ago with no footer, then sweep → stays needs. Needs 4 s old without the footer, then sweep → working. Needs 4 s old with the footer → stays needs. The same in a 30-column pane where the footer wraps (`@agent_since` is set back in time, no sleeps) |
| 3 | A done pane becomes idle after only `select-window` and `select-pane` from the control client, which exercises the `set-hook` registrations. `stop` on the active pane of the client's current window → idle. `stop` with `@agent_test_unfocused on` → done. A done pane in a session with no client, then `seen` → stays done. A done pane, then `goto` to it → idle |
| 4 | With `tmux.conf`'s two format lines applied, render each window's status format (`display -p -t <window> '#{E:window-status-format}'`, and the current format for the current window) for windows with a needs pane, two needs panes (one `!`), done, both, and neither |
| 5 | `sweep` stdout for 0/0, 2 needs, 1 done, both. `show -gv status-right` holds the sweep call followed by the theme's value |
| 6 | Two-pane window with needs → `pane-border-status top`. After `tool-done` → unset. Needs, deny (footer gone), sweep → unset. Single-pane window with needs → unset. Render `pane-border-format` for a needs pane and a working pane |
| 7 | `list` order with A, B needs (A older) and C done. Repeated `next` from a non-listed pane visits A, B, C, then back to A once C is idle. `next` from the only listed pane, or with an empty list → pane unchanged. Target in another session → the client's session switches |
| 8 | `AGENT_STATUS_DRY_RUN=1 menu` prints one item per list entry, with the right labels and `goto` commands. A window named `a#b'c` gives an item whose label shows the name literally. Each printed item command parses on the private server (`source-file -n` on a file holding it). `list-keys -T prefix a` and `A` show the bindings |
| 9 | `goto <pane>` with no client picks the most recently active client. With no clients, no error |
| 10 | `hook` with `CLAUDE_CODE_ENTRYPOINT=sdk-cli` changes nothing |
| 11 | Pane with `@agent_pid` of a killed process, then sweep → all options unset, activity monitoring restored |
| 12 | Covered by 11. There's nothing persisted to test |
| 13 | Any hook → window `monitor-activity off`. `session-end` in the last Claude pane → unset |
| 14 | `hook` without `TMUX_PANE` → nothing changed |
| All | Every `hook` call in the suite produces empty stdout and stderr, including one with no client attached |
| 15 | No test. It's checked after the handoff |

`shellcheck` passes on the script and the test.

## Task cut

This cut keeps each slice mergeable on its own:

1. **Script core and harness.** `hook`, `sync_window`, `is_viewed`, `seen`
   and `sweep`, plus `tests/agent-status.sh` and its cases for requirements 1,
   2, 3 (direct `seen` and `stop`), 5 (sweep output), the 6 and 13 toggles,
   and 10–14. It changes nothing you see. It's the largest slice; if it runs
   long, `sweep` can split into its own task after the hook and harness.
2. **Conf.** `tmux/agent-status.conf` without the keys: options, marker
   option, border format, `status-right` prefix, viewed hooks. Plus the
   harness loading it, and cases for requirement 3 (the `set-hook` path), the
   5 wiring and the 6 render. Nothing sources it yet.
3. **Navigation.** `list`, `next`, `menu`, `goto` and the two key bindings in
   the conf, plus cases for requirements 3 (`goto`), 7, 8 and 9.
4. **Going live.** The `install.sh` symlinks, and the `tmux.conf` source
   line, marker and version note. The README. The harness applying
   `tmux.conf`'s format lines, and the requirement 4 render cases. It's the
   only slice you see, so it lands last.

## Risks and alternatives

- **The dialog footer can change.** If a Claude Code release drops
  `Esc to cancel`, the sweep treats the dialog as closed after the grace
  period, and the pane leaves *needs you* early. That's a missed signal, not
  a wrong jump, and the `Notification` still arrives. The string sits in one
  constant, and the handoff's live check catches a change.
- **Quoted footer text.** If the last 5 lines of a pane show the literal
  text `Esc to cancel` outside a dialog, such as Claude printing this spec, a
  closed dialog stays *needs you* until the next hook event. That's rare,
  and the next prompt or tool clears it.
- **Concurrent tools.** `PostToolUse` sets `working` unconditionally. With
  subagents running tools in parallel, one tool finishing clears `needs`
  while another dialog is still open. `Notification(permission_prompt)`
  sets `needs` again about 6 s later. If it arrives after the dialog closed,
  the next sweep undoes it.
- **Cost per tool call.** A tmux call costs about 3 ms. With the early exit, a
  `PostToolUse` that changes nothing costs a bash start-up plus one tmux call,
  roughly 10 ms. A real change costs roughly 25–40 ms, and that only happens a
  few times per turn.
- **`status-right` jobs** (`#()`) run asynchronously, and their output can lag
  one interval. Hook-driven changes show at once, through `refresh-client -S`.
  Sweep-only changes, such as a killed session, show at the next tick. The
  reviewer measured about 4 s. The worst case is one 5 s interval plus the
  job's run time, so requirement 11's 5 s is approximate by a few
  milliseconds. A closed dialog adds the 3 s grace period on top, which the
  brief allows as a limitation.
- **`pane-border-status top` adds a line to each pane** in a window while one
  of them needs you. The layout shifts by one row and back, and Claude
  receives a resize. I took this over the alternatives below.
- **Turned down:**
  - *Child-process detection of approvals*: fragile with MCP children, and
    covers Bash only.
  - *Transcript parsing*: misses approvals, and the screen check covers
    deny, dismiss and approve at once.
  - *`choose-tree -f` as the picker*: it can't be tested headlessly, and
    wouldn't share the list's order.
  - *Colouring the border instead of labelling it*: `pane-border-style` is
    per window, so it can't single out one pane.
  - *A pitstop `PITSTOP_TASK` guard*: the entrypoint check covers every
    headless run, including ones I start myself.
  - *A user option to assume focus*: tmux's `focused` flag already behaves
    that way for terminals that don't report focus.
  - *Sourcing the whole `tmux.conf` in tests*: it runs tpm and continuum,
    which could restore sessions into the test server.
