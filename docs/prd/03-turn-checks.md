# 3. Checks after every turn

## Problem
Agents report "done" while the build or tests fail. The user finds out later.

## What ships
- Per-folder **checks**: commands such as `npm test` or `cargo test -q`,
  set in the folder's menu or `.relay/checks.json` in the project.
- When an agent ends a turn having changed files, Relay runs the checks in
  that agent's directory, in the background, with a timeout (default 10 min),
  one run at a time per directory.
- Result on the avatar badge (✓ passed / × failed / ring running) and in the
  Review inbox; the output is kept (last 200 lines).
- Option **Send failures back**: Relay types "Checks failed: … (last 30 lines)"
  into the agent's session so it fixes them.

## Not in scope
CI integration, parallel test sharding.

## How it works
RelayCore `CheckSpec` (command, timeout) + `CheckResult`; app `CheckRunner`
runs `/bin/zsh -lc` in the directory (never on the main thread), cancels on
a newer turn.

## Acceptance
Passing and failing checks reach the badge and inbox; a hung check times
out; Send failures back types into the agent; tests for parsing and state.
