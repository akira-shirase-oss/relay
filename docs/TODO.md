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
- [x] 5. Usage and limits (0.6.1): tokens from Claude transcripts (each
      message once) and Codex rollouts, Codex limit % and reset time;
      refreshed after each turn and once a minute only when the file
      changed; notifications at 80 % and 95 %; limit messages on screen
      noted and notified; Overview cards and `relay usage`; Continue on
      Another Account (default login without CLAUDE_CONFIG_DIR); verified
      against real records (3.8M tokens, 67 % matched the file)
- [x] 6. Phone notifications (0.6.2): ntfy, off by default; topic URL in the
      Keychain (https, or http to this Mac only); short title + session name,
      never code or output; quiet hours; only-when-away (idle ≥ 5 min); Send
      Test; verified against a local listener (no command text leaked)

## 0.7.0: safety and automation
- [x] 7. Secret scanning (0.8.0, built by a second Claude Code session in
      its own worktree, coordinated over relay msg): `SecretScanner` (core,
      tests per pattern and per false positive); Review inbox Commit and
      Merge scan what they would add and ask first; Export Transcript asks
      and can mask; board posts and messages are masked before they are
      stored or handed to agents
- [ ] 8. Scheduled agents

## Fixes from use (reported by the maintainer)
- [x] 0.5.3: prompts reach Codex (bracketed paste); `ask`/`wait` need proof
      something started; `relay --version` and helper paths when run by name
- [x] 0.6.0: inline rename (the popover floated mid-screen); dropping files
      and images on a terminal pastes their quoted paths; moving a session
      to a folder takes the sessions it opened along

- [x] 0.6.2: notifications never showed: macOS refuses notification
      permission to self-signed apps ("not allowed for this application").
      Fallback to system script notifications; Settings ▸ Notifications shows
      the permission and sends a test; bundle.sh signs with an Apple
      Development / Developer ID certificate when the Mac has one.

- [x] 0.7.0 Relay primer: claude, codex and grok started in a Relay session
      are told which session/folder they are in, who else is working there, and
      to use relay new/ask/msg/claim/remember (claude: --append-system-prompt-file,
      codex: -c developer_instructions, grok: --rules). Settings ▸ Agents.
      OpenCode v2 runs in a background service: not yet.

- [x] 0.7.1 (tested from inside Relay by Claude Code): Metal panes keep two
      drawables, not three (32.5 MB less per visible pane on a full Retina
      window); sessions with an all-digit id were unreachable by team
      commands; sessions found by title or agent name everywhere; agents get
      the board once per conversation, then only what is new each prompt;
      board/messages/memory/titles cannot carry terminal escapes into another
      session (OSC 52 clipboard writes, retitles, screen wipes); peers on one
      line; sidebar waiting count per section; no build warnings

- [x] 0.7.2: relay wait and read still work after a session's shell exits
      (`relay new -- 'make test; exit'`): wait exits with the job's own
      status, read shows its last screen (last 20 closed sessions kept)

- [x] 0.8.0 Remote Control: the paired phone lists sessions, reads screens,
      presses keys and replies, from anywhere. Outgoing HTTPS to ntfy only,
      end-to-end AES-256-GCM (key in the QR code's fragment), fresh-once
      commands, unpair by new key, action log in Settings. Page in
      docs/remote (GitHub Pages). Next: Claude's PreToolUse requests as
      Allow/Deny cards (hooks), Web Push so iPhone shows a banner without
      the ntfy app.

- [x] 0.8.0 Agent inbox (tested from inside Relay by Claude Code, two agents
      talking over it): agents message the user (`relay msg you`;
      notification, sidebar bubble, Team tab highlight, `relay inbox` outside
      Relay); `relay inbox --wait [--from WHO] [--timeout S]`; `--deliver`
      queues until the agent waits and never types into a permission menu,
      y/n or password prompt (PromptGuard); messages from the Team tab are
      typed in when the agent waits; read receipts in `relay board` and the
      Team tab; a number or id reaches a session in another folder; inbox
      lines carry time and how to reply
- [x] 0.8.0 Live team test (Claude Code builds, Codex tests, in a second
      copy of Relay; every fix re-run live). Fixed:
      - Codex would not start in "Relay decides": 0.178 removed
        `--full-auto`; now `--sandbox workspace-write --ask-for-approval on-request`.
      - A failed check was typed into whatever was on screen: it answered
        Claude's folder-trust menu ("No, exit"). Check failures now go back
        only when no question is on screen (PromptGuard), and only after a
        turn that changed files (a reply no longer re-runs and re-sends them).
      - Codex showed "waiting" through whole turns: its notify also fires
        for the hidden turn that names a thread (`{"title": …}`), now
        ignored; and an agent whose hook reports only finished turns starts
        its next turn on a submitted line, keeping the silence guess.
      - Review and the collision guard credited a turn with the whole dirty
        tree (another agent's files, Relay's own `.relay/`): a turn now gets
        what changed since it began, less what others reported meanwhile;
        Review items keep earlier turns' files; new files count their lines.
      - Claims were not enforced when Claude ran in its own auto or
        accept-edits mode, or Relay in "ask": an edit to another session's
        claimed file now makes Claude ask, in every mode.
      - Inside a sandbox, `relay` said "Relay is not running"; it now says a
        sandbox blocks it and to run the command outside (the primer too).

## Open decisions for the maintainer
- Create a free Apple Development certificate (Xcode ▸ Settings ▸ Accounts ▸
  your Apple ID ▸ Manage Certificates ▸ + Apple Development) so releases are
  signed and Relay's own notifications (clickable, named Relay) work.
- Install Relay's hooks into the real Claude Code and Codex settings
  (`relay hooks install claude|codex --write`): needed for exact status,
  full replies, per-action permissions, collision tracking.
