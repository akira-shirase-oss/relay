# 6. Phone notifications

## Problem
Agents wait for hours while the user is away from the Mac.

## What ships
- Opt-in in Settings: send "needs you", "finished" and "checks failed" to the
  user's phone through **ntfy** (a topic URL the user chooses, self-hosted or
  ntfy.sh). Message text is short and never includes code or output.
- Quiet hours and a per-session mute; a test button.

## Acceptance
Off by default; nothing sent until configured; a test notification arrives;
tests for the message builder (no output leaks).
