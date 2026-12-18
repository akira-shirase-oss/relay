# 2. Collision guard and claims

## Problem
Two agents edit the same file in the same checkout and silently overwrite
each other's work, or one runs a formatter over files the other is changing.

## What ships
- Relay records which files each agent edits (Claude PostToolUse for
  Edit/Write/MultiEdit; for other agents, files changed between turns).
- **Collision warning** when a second session edits a file another live
  session edited in the last 30 minutes in the same directory: a
  notification, a ⚠ on both avatars, and a note to both agents through the
  board ("Codex #4 is also editing src/api/user.ts").
- **Claims:** `relay claim PATH… [--for 2h]`, `relay release PATH…`,
  `relay claims`. With Agent Permissions on Relay decides, an edit inside
  another session's claim is answered "ask" (the user decides) with the
  reason. Claims end when their session closes or the time runs out.
- Claims and recent edits listed in the Team tab.

## Not in scope
Locking files on disk; merging edits automatically.

## How it works
RelayCore `EditLedger` (path → [(session, time)], pruned) and `Claims`
(path prefix matching, expiry). The PreToolUse decision consults claims; the
PostToolUse report feeds the ledger.

## Acceptance
Unit tests for overlap, prefixes, expiry; end to end: two sessions editing
one file produce one warning each; a claimed path is answered "ask" for the
other session and "allow" for the owner.
