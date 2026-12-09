---
status: approved
---

# Claude session status in tmux

## Problem

I run several interactive Claude Code sessions at once, spread over tmux panes
and windows, and I lose track of them. Nothing in tmux shows which sessions are
waiting on me and which have finished without me looking.

Today the only signal is a macOS notification from a Claude Code hook. It
disappears, so once I miss it nothing remembers that a session wanted me. Each
session's notification replaces the previous one. Clicking a notification only
gets me to the right pane when that pane is in the tmux session I'm attached to.

tmux's own activity flag doesn't help. `monitor-activity` is on, and Claude's
spinner sets it constantly, so a flagged Claude window tells me nothing.

herdr solves this by tracking agent state per pane, but it replaces tmux, which
I want to keep. Background: `tmp_notes/herdquarters-for-pitstop.md`.

## Outcome

From any tmux window, the window list and status line show which Claude
sessions need me (waiting on a permission or a question) and which have
finished since I last looked. Within a window, the pane that needs me is
labelled. Every display matches a session's state within 5 seconds of Claude
Code reporting a change, or of me viewing a finished session. The one
exception is a dismissed dialog that Claude Code doesn't report (requirement 2). One key cycles
through the sessions that need me or have finished, in any tmux session. Another key opens a
picker of all of them, each labelled with its tmux session and window. Once
I've looked at a finished session, it stops asking for attention. Clicking a
Claude notification takes me to the exact pane that sent it.

## Requirements

1. Each tmux pane running an interactive Claude Code session has one of these
   states:
   - **working**: Claude is processing. This state isn't displayed. It only
     clears the attention states.
   - **needs you**: Claude is showing a permission, question or input dialog.
   - **done**: Claude finished its turn or went idle, and I haven't viewed the
     pane since.
   - **idle**: finished, and I have viewed it.

   A pane where Claude has started but reported nothing yet has no state.
2. The state follows the session as it changes. However a dialog closes
   (approved, denied, dismissed or interrupted), the pane leaves *needs you*
   no later than the next event that Claude Code reports for that session. It
   then takes whatever state Claude is in next. Known limitation: if Claude
   Code reports nothing when a dialog is dismissed, the pane stays *needs you*
   until its next event. The spec shortens this where a hook allows.
3. A pane counts as viewed while it is the active pane of the current window
   of a session that has an attached client, and that client's terminal has
   focus. With several clients attached, it's enough for any one of them to
   show the pane with focus. A pane that finishes while I'm in another app
   becomes *done*.
   - A pane that finishes while it's viewed goes straight to *idle*.
   - A *done* pane turns *idle* as soon as it becomes viewed.
   - A pane in a session with no attached client is never viewed, so it stays
     *done*.
   - If the terminal doesn't report focus, an attached client counts as
     focused.
4. The tmux window list marks every window that contains a *needs you* pane
   or a *done* pane, and the two markers are distinguishable.
5. The status line shows how many panes on the tmux server are *needs you*
   and how many are *done*. The count is empty when both are zero.
6. In a window with more than one pane, the border of a *needs you* pane carries
   a label saying it needs input.
7. One key jumps to the next pane needing attention, across all tmux sessions.
   - The panes needing attention form one list: *needs you* panes first, then
     *done* panes. Within each state, the pane that entered it earliest comes
     first.
   - If the current pane is in the list, the key goes to the entry after it,
     wrapping around to the start. Otherwise it goes to the first entry.
   - Example: A and B are *needs you* (A older), C is *done*, and I'm in a
     shell. Presses go to A, then B, then C. C turns *idle* when viewed, so
     the next press goes back to A.
   - If the target is in another tmux session, the current client switches to
     that session.
   - If the list is empty, or the current pane is the only pane in it, tmux
     shows a short message and nothing moves.
8. One key opens a picker listing every *needs you* and *done* pane across all
   tmux sessions. Each entry shows the pane's state, session and window name.
   Choosing an entry goes to that pane, the same way as requirement 7.
9. Clicking a Claude Code notification brings the terminal app to the front.
   The most recently active tmux client then goes to the pane that sent the
   notification, switching session if needed. If no client is attached, the
   click only raises the terminal.
10. A headless Claude Code session never changes the state of the pane it was
    started from. This covers any `claude -p` run, not only pitstop workers.
11. Within 5 seconds of Claude Code no longer running in a pane, that pane stops
    showing a state. This includes sessions killed without exiting cleanly.
12. Claude state doesn't survive a tmux restore, because the sessions it
    described are gone. Panes restored by resurrect/continuum start without
    one.
13. A window containing a pane that runs Claude Code doesn't raise tmux's
    activity flag, even if it also holds other panes. Activity monitoring is
    unchanged for windows without Claude Code. Losing activity signals from
    the shell panes in a mixed window is an accepted tradeoff.
14. Sessions outside tmux behave as today: no errors, and notifications are
    unchanged.
15. This feature changes nothing in the pitstop repo. Requirements 9, 10 and
    14 are checked live after the hand-off (see Delivery):
    - **9:** clicking a notification from a pane in another tmux session goes
      to that pane.
    - **10:** running `claude -p` from a shell pane leaves the pane without a
      state, during the run and after it.
    - **14:** running `claude` outside tmux shows no errors, and a notification
      still arrives.

## Delivery

The pitstop repo owns the Claude Code settings (`global/settings.json`) and the
notification hook (`hooks/notify.sh`). Two changes are needed there:

- wiring the hooks in
- pointing the notification's click at this repo

I make them by hand once this feature is merged, not as pipeline tasks.

The spec stage writes `pitstop-handoff.md` next to this brief. It's a
standalone instruction file that a Claude session working in `~/dev/pitstop`
can carry out without reading anything else. It gives the exact changes, the
order to make them in, and the checks in requirement 15.

Requirements 1–8 and 11–13 are accepted before the hand-off, by calling this
repo's scripts directly the way the hooks would.

## Out of scope

- Why macOS notifications go missing (Focus modes, notification permissions),
  and any other change to the notifications beyond requirement 9.
- Agents other than Claude Code.
- A sidebar, dashboard pane or any UI beyond tmux's status line, window list,
  borders, messages and pickers.
- pitstop's own blocked tasks in the picker, and every change to `bin/pitstop`
  (`pitstop open`, run windows, a summary file). Those are later pitstop
  features.
- The `CLAUDE.md` rule for running long-running commands in named tmux windows.
- Showing plan usage.

## Open questions

- None that change the scope as far as is known. The spec establishes these
  facts:
  - whether hooks fire in `claude -p`, and how to tell a headless session
    from an interactive one
  - which hook events fire when a dialog is denied, dismissed or interrupted
  - which tmux hooks fire on pane, window and client-focus changes in
    tmux 3.8

  If one of them means a requirement can't be met as written, the spec stops
  and I decide. That includes requirement 10 needing a change to
  `bin/pitstop`, or only being achievable for pitstop workers.
