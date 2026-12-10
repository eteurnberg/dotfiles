# Pitstop handoff: wire Claude Code into tmux agent status

These are instructions for a Claude Code session working in `~/dev/pitstop`.
Carry them out as written. They're self-contained.

## Context

The dotfiles repo (`~/dev/dotfiles`) now ships `~/.config/tmux/scripts/agent-status`.
Claude Code hooks call it to record each interactive session's state on its
tmux pane: *working*, *needs you*, *done* or *idle*. tmux shows the state in
the window list and status line, and two keys jump to waiting sessions.

The script does all of the checking itself:
- it ignores sessions outside tmux
- it ignores headless `claude -p` runs (`CLAUDE_CODE_ENTRYPOINT` other than
  `cli`)
- it always exits 0 and prints no errors

So pitstop only has to call it. Don't change `bin/pitstop`.

## Before you start

1. The dotfiles feature `tmux-agent-status` must be merged into dotfiles'
   master. Check that `~/.config/tmux/scripts/agent-status` exists and is
   executable.
   - If it's missing, run `~/dev/dotfiles/install.sh symlinks` and reload tmux
     with `prefix + r`.
   - If it's still missing, stop and tell the user. The dotfiles side isn't
     merged yet.
2. Commit on the branch pitstop currently has checked out. At the time of
   writing that's `development`. If you're unsure, ask the user.

## Change 1: wire the hooks in `global/settings.json`

Define one command string per event. A missing script must stay silent, as
`notify.sh` already handles that case:

```sh
[ -x ~/.config/tmux/scripts/agent-status ] && ~/.config/tmux/scripts/agent-status hook <event>; exit 0
```

Add these entries to the existing `hooks` object. Where an event already has
an entry, such as `UserPromptSubmit`, `Stop` or `SessionEnd` running
`caffeinate.sh`, add the new command as an extra item in that entry's `hooks`
array. Keep the existing commands, and keep valid JSON.

| Hook event | Matcher | `<event>` argument |
|---|---|---|
| `SessionStart` | `startup\|resume\|clear` (not `compact`, which fires mid-session) | `session-start` |
| `UserPromptSubmit` | none | `prompt` |
| `PermissionRequest` | none | `needs` |
| `Notification` | `permission_prompt\|elicitation_dialog\|elicitation_url_dialog` | `needs` |
| `PostToolUse` | none | `tool-done` |
| `Stop` | none | `stop` |
| `SessionEnd` | none | `session-end` |

For `Notification`, add a **new** matcher group beside the existing
`notify.sh` group. Don't change the existing group's matcher.

Check the file with `jq . global/settings.json`.

## Change 2: point the notification click at `goto` in `hooks/notify.sh`

Today, inside `if [ -n "${TMUX_PANE:-}" ]`, the click action is:

```sh
focus="tmux select-window -t '$TMUX_PANE'; tmux select-pane -t '$TMUX_PANE'"
```

That only works when the pane is in the session the client is attached to.
Replace it with a call to the dotfiles script when it exists, and keep the old
action as the fallback:

```sh
agent_status="$HOME/.config/tmux/scripts/agent-status"
if [ -x "$agent_status" ]; then
    focus="'$agent_status' goto '$TMUX_PANE'"
else
    focus="tmux select-window -t '$TMUX_PANE'; tmux select-pane -t '$TMUX_PANE'"
fi
```

Leave the line that prepends `open -b '$__CFBundleIdentifier'` unchanged, so the
terminal is still raised first. Make no other change to `notify.sh`.

Update the comment above the block to say that the click goes through
`agent-status goto`, which switches session when needed.

## Change 3: docs

pitstop's `README.md` describes the `settings.json` hooks, with a hooks
table. Add one row or line there saying that the `agent-status` hooks come from
dotfiles' `~/.config/tmux/scripts/agent-status` and do nothing outside tmux.

## Check it live

The dotfiles feature's requirements 9, 10 and 14 are accepted here. Restart any
running Claude sessions first, because they read hooks at start-up.

1. **Positive control: the hooks are wired.**
   1. In a tmux pane, start `claude` and note the pane id (`echo $TMUX_PANE`
      in that pane before starting).
   2. Ask it: "use the Bash tool to run `touch x`, then run `sleep 10`". The
      `touch` needs permission, and the sleep leaves time for step 4.
   3. While the dialog is open, run `tmux show -pv -t <pane> @agent_state`
      from another pane. It should print `needs`, and `!` should show next to
      the window's name.
   4. Approve the dialog, then switch to another window within 10 s.
   5. The state should become `done`, and `✓` should show.

   If this fails, the other checks prove nothing. Fix the wiring first.
2. **Requirement 9, notification click:**
   1. In tmux, start `claude` in a pane of a *second* tmux session.
   2. Ask it to run a command that needs permission, e.g. `touch x`.
   3. Switch your client back to the first session.
   4. When the notification appears, click it. Your client should switch to
      the second session, and land on that exact pane.
3. **Requirement 10, headless:**
   1. In a shell pane, run `echo $TMUX_PANE` and note the id, e.g. `%7`.
   2. From a second pane, run `tmux show -pv -t %7 @agent_state`. It should
      print nothing.
   3. In the first pane, run
      `claude -p --allowedTools Bash "use the Bash tool to run: sleep 15; then say hi"`.
      The sleep keeps the run going long enough to observe it, and the Bash
      call fires the tool hooks.
   4. From the second pane, run the same `show` again while it runs, and once
      more after it ends.

   Empty output every time is the pass. Also check that no window marker
   appears.
4. **Requirement 14, outside tmux:**
   1. In a terminal tab that is **not** in tmux, run `claude`.
   2. Ask it something that needs permission.
   3. Check that no hook error appears and the notification still arrives.
5. **Dialog footer still matches:**
   1. While a permission dialog is open in a tmux pane, run this from another
      pane. It reads only the tail the sweep reads, and should print at least
      `1`:

      ```sh
      tmux capture-pane -pJ -t <pane> | grep -v '^[[:space:]]*$' | tail -5 | grep -c 'Esc to cancel'
      ```

   2. Leave the dialog open for more than 10 s. `tmux show -pv -t <pane> @agent_state`
      should still print `needs`.
   3. Deny the dialog with Esc. Within about 10 s, the pane's `!` marker
      should disappear.
   4. Repeat steps 1 and 2 with an AskUserQuestion dialog. Ask Claude to "use
      AskUserQuestion to ask me tea or coffee".

Report each check as pass or fail. If check 5 fails, the footer string in
dotfiles' `agent-status` (`AGENT_DIALOG_FOOTER`) needs updating there, not in
pitstop.

## Commit

Use conventional commits, for example
`feat(hooks): report session state to tmux agent-status`. Commit
`global/settings.json`, `hooks/notify.sh` and any README change.
