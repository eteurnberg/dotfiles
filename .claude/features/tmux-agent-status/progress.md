# tmux-agent-status: progress

## 01-hook-state: Claude Code hook events set each tmux pane's agent state, proven against a private tmux server (2026-12-10)

Fixed the flaky test that blocked the last attempt. The '@agent_since' check now takes the time before and after the hook runs and passes if the recorded value falls between them, so a clock tick during the hook no longer fails it. Following the reviewer's first note, I added a case that runs the hook on a pane that doesn't exist (%999). It checks that the hook prints nothing and changes no state. That silence check still can't fail on its own, because the script hides tmux's error output and main() also discards the hook's output. What the case does prove is that a bad pane leaves state alone. I left the client-refresh assertion (the reviewer's second note) to a later task. The full suite passed 40 runs in a row with no failures, shellcheck is clean, and every acceptance command passes. The change is one new commit, b3e2bc6; earlier commits are unchanged.

Learnings:
- tests/agent-status.sh: don't compare timestamps to a `date +%s` taken after the action. Take the time before and after, and check the value falls in between.
- Hook silence is enforced in two places: the t() wrapper discards tmux's error output, and main() sends cmd_hook's output to /dev/null. So the 'All: ... is silent' checks only catch bash syntax errors and output from the script itself.
- The tests use labels 'R<n>: ...' and 'All: ...'. The hook() helper in tests adds a silence check to every hook call.

Follow-ups:
- Add a test that `seen` and state-changing hooks refresh clients, for example by checking that the control-mode client receives a %-notification line. The spec doesn't list this as a case yet.
