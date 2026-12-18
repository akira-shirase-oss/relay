# Relay to-do

Status: [ ] not started · [~] in progress · [x] done (with the version it shipped in)

## 0.5.0: trust what agents did
- [x] 1. Review inbox (0.5.0): queue model + tests; detect finished work on
      turn end; Inbox view (list, diff, actions); Merge / Commit / Set aside
      (git stash, recoverable) / Send back / Dismiss; `relay review`;
      end-to-end run (create, update, clear after commit); released
- [x] 2. Collision guard (0.5.1): edit ledger + claims (core, tests);
      PostToolUse feed and turn-end files for other agents; warnings
      (notification, ⚠ on both sessions, board message to both agents);
      `relay claim/release/claims`; claims hand edits to the user in every
      automatic mode; released when a session closes; end-to-end run
- [x] 3. Turn checks (0.5.2): `.relay/checks.json` + runner (timeout,
      bounded output, process-group stop); runs after turns that changed
      files, newer turn cancels older; ✓/×/running on the avatar; result in
      the inbox; failure note typed back while the agent waits; `relay checks
      show|set|run|last|clear`; folder menu "Checks After Each Turn…";
      end-to-end run (fail → note → fix → pass)

## 0.6.0: less repeating, fewer surprises
- [x] 4. Project memory (0.6.0): per-project entries (decision, convention,
      warning, note; pin), capped context given at every SessionStart,
      `relay remember/memory/forget`, agents forget only their own entries,
      `relay memory export` → .relay/MEMORY.md, Memory view in the Team tab;
      end-to-end run
- [ ] 5. Usage and limits
- [ ] 6. Phone notifications (ntfy, opt-in)

## 0.7.0: safety and automation
- [ ] 7. Secret scanning
- [ ] 8. Scheduled agents

## Fixes from use (reported by the maintainer)
- [x] 0.5.3: prompts reach Codex (bracketed paste); `ask`/`wait` need proof
      something started; `relay --version` and helper paths when run by name
- [x] 0.6.0: inline rename (the popover floated mid-screen); dropping files
      and images on a terminal pastes their quoted paths; moving a session
      to a folder takes the sessions it opened along

## Open decisions for the maintainer
- Install Relay's hooks into the real Claude Code and Codex settings
  (`relay hooks install claude|codex --write`): needed for exact status,
  full replies, per-action permissions, collision tracking.
