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
- [ ] 3. Turn checks: check spec + runner; badge + inbox; send failures back;
      `.relay/checks.json`; end-to-end run; release

## 0.6.0: less repeating, fewer surprises
- [ ] 4. Project memory
- [ ] 5. Usage and limits
- [ ] 6. Phone notifications (ntfy, opt-in)

## 0.7.0: safety and automation
- [ ] 7. Secret scanning
- [ ] 8. Scheduled agents

## Open decisions for the maintainer
- Install Relay's hooks into the real Claude Code and Codex settings
  (`relay hooks install claude|codex --write`): needed for exact status,
  full replies, per-action permissions, collision tracking.
