# 5. Usage and limits

## Problem
Limits hit mid-task without warning; there is no view of what each session
costs.

## What ships
- Per session and per day: tokens and cost reported by the agents where
  available (Claude Code transcripts record usage per message; Codex
  rollouts record token counts), shown in the Overview and a Usage panel.
- When a session hits a rate limit (Claude StopFailure / limit messages),
  the session shows when it resets and offers **Continue on another
  account** (same conversation, using the user's own logins).
- No proxying, no automatic rotation unless the user turns it on; the
  providers' terms are the user's call and are pointed out in Settings.

## Acceptance
Numbers match the agents' own records for a sample; limit state appears
from a recorded limit message; tests for the parsers.
