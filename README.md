# Relay

A light, native macOS terminal for running coding agents.

Relay hosts the agents you already use (Claude Code, Codex, Gemini CLI, Devin,
OpenCode, Aider and others) and tells you which one needs you. It has no AI of
its own, no account, no telemetry and no cloud: it is a terminal with a good
sidebar.

- **Sessions sidebar.** Every session shows what it is doing: idle, running a
  command, agent working, or **agent waiting for you**. The header counts
  waiting agents.
- **Notifications.** When an agent asks for something, finishes, or goes
  quiet while you are in another session or app, Relay posts a macOS
  notification and badges the Dock. Clicking it opens the session.
  ⌘J jumps to the next session that needs you.
- **Launcher (⌘K).** Start an agent in the current folder, open a recent
  folder, or run any command in a new session. **⌥↩** starts the agent in a
  fresh git worktree (`<repo>.worktrees/<agent>-<time>`, branch
  `relay/<name>`), so several agents can work on one repo without colliding.
- **Blocks.** With the zsh integration, every command is recorded with its
  exit status and duration in the inspector (⌘I), where you can copy or
  re-run it. ⌘↑ / ⌘↓ jump between prompts.
- **Changes.** The inspector lists the uncommitted changes in the focused
  session's repository, with a coloured diff for each file.
- **Splits.** ⌘D splits right, ⇧⌘D splits down; the unfocused pane is dimmed.

## How Relay knows what an agent is doing

In order of precedence:

1. **Program status** (OSC 7501) and **progress reports** (OSC 9;4) when the
   agent sends them.
2. **Notifications** the agent sends (OSC 9 and OSC 777), and the bell.
3. **Exit status** of the agent's command (from the shell integration).
4. **Silence:** an agent that has printed nothing for 5 seconds is marked
   "May need you". This is a guess, and it is labelled as one.

Agents are recognised by command name, through `npx`, `bunx`, `pnpm dlx`,
`sudo`, `time`, `VAR=value` prefixes and npm package names.

## Shell integration

Relay injects a small zsh script (no edits to your dotfiles): it points
`ZDOTDIR` at its own folder, whose `.zshenv` restores yours and then adds two
hooks that emit standard OSC 133 command marks and OSC 7 for the working
directory. Your `.zshrc`, prompt theme and plugins load exactly as before.
Other shells run normally, without blocks.

## Build

Requires macOS 15 and Xcode 26 or later (Swift 6.2+).

```sh
swift test                      # core logic tests
scripts/bundle.sh --open        # build build/Relay.app and open it
scripts/bundle.sh --install     # also copy it to ~/Applications
```

`Relay /some/folder` opens the first session in that folder.

## Layout

| Path | What |
|---|---|
| `Sources/RelayCore` | Pure logic, no AppKit: shell marks, agent detection, the activity state machine, git worktrees and diffs, the zsh integration. Unit tested. |
| `Sources/Relay` | The AppKit/SwiftUI app: window, sidebar, inspector, launcher, panes. |
| `Tests/RelayCoreTests` | Swift Testing suite. |
| `scripts/bundle.sh` | Builds and ad-hoc signs `Relay.app`. |
| `scripts/make-icon.swift` | Renders the app icon from `Resources/icon-source.png`. |

The terminal emulator is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)
(MIT), rendered with Metal.

## Licence

MIT
