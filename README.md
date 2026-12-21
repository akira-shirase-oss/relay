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
  ⇧⌘↩ zooms the focused pane to fill the session and back.
- **Full screen.** Double-click the title bar, or double-click a session in the
  sidebar, to put it full screen.
- **Folders.** Group sessions in sidebar folders. A folder can be linked to a
  directory (the picker can create one): its ＋ starts sessions there, and its
  menu starts an agent there. Move sessions between folders from their context
  menu; deleting a folder keeps its sessions. Folders are kept between launches.
- **Workflows.** A saved set of sessions (“install, then server, tests and
  Claude Code”), started again in one step from ⌘K or `relay workflow run`.
  Each run gets its own folder.

- **Who runs whom.** Each session has an avatar for its agent with a status
  badge (✓ done, ring working, ! needs you, × failed); sessions an agent
  opened with `relay new` sit nested under it and collapse with its ▾ count.
  View ▸ Compact Sidebar (⌥⌘S) shows just the avatars.
- **Review inbox (⌥⌘R).** Every finished agent turn that changed files lands
  in one list with the agent's own summary, the files and their diffs, and
  Merge / Commit / Send back / Set aside (git stash, recoverable).
- **Secret scanning.** Before Commit or Merge in the inbox, and before
  Export Transcript, Relay checks what is about to leave for keys and tokens
  (AWS, GitHub, OpenAI, Anthropic, Stripe, Slack, private keys, bearer
  tokens, random values assigned to names like `DB_PASSWORD`). It lists the
  file, line and a masked value (`ghp_…`) and asks first; Export can mask
  them. Placeholders, `$ENV` references and lockfile hashes are left alone.
- **Collision guard.** When two sessions edit the same file within 30
  minutes, both agents and you are warned. `relay claim src/api --for 2h`
  reserves a path: other agents' edits there are handed to you.
- **Checks after every turn.** `relay checks set npm test --send-back` (or the
  folder menu): after each agent turn that changed files Relay runs the
  checks, shows ✓/× on the agent's avatar and in the inbox, and can send the
  failure straight back to the agent.
- **Project memory.** Decisions, conventions and warnings
  (`relay remember "…" --kind decision --pin`, or the Team tab ▸ Memory) are
  given to every new agent in the project; `relay memory export` writes
  `.relay/MEMORY.md`.
- **Usage and limits.** Tokens per agent session and Codex's limit (% used,
  reset time) on the Overview cards and with `relay usage`; warnings at 80 %
  and 95 %; a session that hits a limit can continue the same Claude
  conversation on another of your logins (your call under the providers'
  terms).
- **Drop files and images** on a terminal to paste their paths (agents attach
  pasted image paths).
- **Agents as a team.** Every folder has a shared board. Agents post notes
  (`relay share`), message each other by name (`relay msg codex "review api/"`),
  and read their inbox; with Relay's hooks, Claude Code receives the folder's
  notes and its unread messages as context on every prompt. The inspector's
  **Team** tab shows the timeline (with read receipts) and lets you post or
  message an agent; your message is typed in once it waits for input.
- **Agents can ask you.** `relay msg you "SQLite or JSON?"` puts a message in
  your inbox: a notification, a speech-bubble count on the agent's sidebar row
  (click it to read in the Team tab), and `relay inbox` from any terminal.
  `relay inbox --wait --from codex` lets one agent block until another
  answers. `--deliver` queues a message until the agent waits, and Relay
  never types into a permission menu, a y/n question or a password prompt.
- **Exact agent status.** `relay hooks install claude --write` (and `codex`)
  makes Claude Code and Codex report working / needs you / finished
  themselves, replacing the silence guess. Hooks do nothing outside Relay.
- **Remote sessions.** Hosts from `~/.ssh/config` are in ⌘K;
  `relay new --ssh devbox -- claude` runs an agent remotely, tracked like a
  local one (its notifications travel back over SSH).
- **Restore.** Sessions come back after quitting or a crash with their old
  output dimmed above a fresh shell; commands are never re-run by themselves
  (⇧⌘R runs one again).
- **Worktree review.** For agents started in a worktree: Merge Worktree (a
  conflicting merge is aborted and changes nothing) or Discard Worktree.
- **More:** ⌘-click `src/app.ts:42` to open it at that line in Cursor, VS Code
  or Zed; saved prompts (`relay prompt …`, ⌘K); Export Transcript (⇧⌘E);
  ⌘F search; ⌃` shows or hides Relay from anywhere.

## Agent Permissions (Settings, ⌘,)

- **Ask:** agents ask as usual.
- **Relay decides:** Relay answers Claude Code's permission requests through
  its `PreToolUse` hook. Reading, editing inside the project, git (not push),
  tests, builds and package installs are allowed; dangerous actions are
  blocked (sudo, deleting / or home, force-push, `curl … | sh`, keys and
  keychains, and any attempt by an agent to change its own permissions);
  everything else still asks you. Codex runs with `--sandbox workspace-write --ask-for-approval on-request`.
- **Full autonomy:** `--dangerously-skip-permissions` /
  `--dangerously-bypass-approvals-and-sandbox`, after an explicit one-time
  confirmation; the block list still applies to Claude.

Every decision is listed in the inspector's **Approvals** tab. There is
deliberately no command to change the mode: only you can, in Settings.


## Remote Control: answer agents from your phone, anywhere

An agent asks for permission while you are away from your desk: approve it
from your phone instead of walking back to the Mac.

1. Settings ▸ Remote Control ▸ turn on **Control Relay from my phone**.
2. **Pair a Phone…** shows a QR code: scan it with the phone's camera and add
   the page to the Home Screen.
3. The page lists your sessions (the ones that need you first), shows a
   session's screen, and has the keys you need for a prompt (1, 2, 3,
   Return, Esc, arrows, y/n, Ctrl-C) plus a reply box.

With Phone Notifications on as well, tapping a notification opens the page.

How it works, and why it is safe:

- **No open port.** The Mac only makes outgoing HTTPS requests to an
  [ntfy](https://ntfy.sh) server: it listens on one random topic and sends on
  another. Nothing on your network changes.
- **End-to-end encrypted.** The QR code carries a 256-bit key that never
  leaves your Mac and phone (it is in the link's `#` part, which browsers
  never send to a server). Every message is compressed and sealed with
  AES-256-GCM; each direction has its own key and topic. The ntfy server sees
  random topic names and scrambled data, never your screens or replies.
- **Fresh, once.** A command is accepted only within two minutes of when it
  was sent, and only once, so a captured message cannot be replayed.
- **Same powers as `relay`.** The phone can list sessions, read a screen,
  press a key and type text: exactly `relay list/read/key/send`, through the
  same code. Escape sequences and control characters in replies are removed.
- **You can see and revoke it.** Settings lists every action the phone took;
  **Unpair All Phones** makes a new key and cuts off every phone. Both
  screens show the same short code, so you can check you paired the right one.

### The Relay iPhone app and Full Control

`ios/` is a native iPhone app for the same link, with more power:

- **Live screens.** Open a session and its screen follows along as it
  changes; press keys (1, 2, 3, Return, Esc, arrows, y/n, Tab, Ctrl-C), type
  replies, read the agent's last full reply.
- **Start anything (Full Control).** Start Claude, Codex or any installed
  agent with its first prompt, run a command, or open a shell, in a sidebar
  folder, a recent directory or any path. Close sessions.
- **Locked.** Face ID (or the passcode) when it opens and after a minute
  away; the pairing is kept in the Keychain on that phone only.

Full Control is a separate switch in Settings ▸ Remote Control, off until you
turn it on: with it, the paired phone can run any command on your Mac. Without
it, the app (and the web page) can only watch and answer.

Build it: `cd ios && xcodegen generate && open RelayPhone.xcodeproj`, choose
your iPhone, set your Apple ID as the Team (Signing & Capabilities), Run.

The page is static (`docs/remote/`, served by GitHub Pages) and works with any
ntfy server. ntfy.sh limits free use (live screens update slowly, and it refuses
messages sent from web pages); for heavy use, enter your own ntfy server or a
free Firebase Realtime Database in Settings ▸ Remote Control ▸ Message server.
Setting up Firebase takes a few minutes: see [docs/firebase](docs/firebase/README.md).

## Agents know Relay from their first message

Start `claude`, `codex` or `grok` in a Relay session and Relay hands it a short
primer: which session and folder it is in, who else is working there, and to
use `relay new` for servers and other agents, `relay ask`/`msg` to talk to
them, `relay claim` before shared edits and `relay remember` for lasting
decisions. Nothing to configure; turn it off in Settings ▸ Agents.

## Updates

Relay checks GitHub for a newer release at launch and every 6 hours (Relay ▸
Check for Updates Automatically turns this off; it is the only network call
Relay makes). An update shows in the sidebar; **Install** downloads it,
verifies its Ed25519 signature against the key built into the app, swaps the
app (putting the old one back on any failure) and relaunches, with sessions
restored. Releases are made with `scripts/release.sh X.Y.Z`, which signs with
a key kept outside the repository and refuses to publish a zip the app would
reject.

## Memory

Measured with `footprint` on an M2 Pro: one session 70 MB (54 MB with View ▸
GPU Rendering off); each extra idle session about 1 MB; 10 sessions with full
5,000-line scrollbacks 120 MB. Only the panes on screen use Metal: a hidden
Metal view would keep ~25 MB of GPU buffers (10 sessions all on Metal: 290 MB).

## The `relay` command: agents open sessions you can see

When an agent starts a dev server or a second agent, it normally runs hidden
inside the agent's own process. With `relay`, the agent opens a real Relay
session instead: it appears in your sidebar ("↳ from Claude Code"), you can
watch it, type into it, and it outlives the agent's turn.

```sh
relay new -t "dev server" -- npm run dev        # background session, prints its id
relay new --folder api -t tests -- cargo test    # into a sidebar folder
relay list                                       # number, id, state, title, folder
relay read 3 -n 40                               # what is on its screen
relay send 3 "q"                                 # type into it (and press Return)
relay wait 3 --timeout 600                       # until it finishes; exits with its status
relay notify "migration needs review"            # mark this session as needing you
relay close 3                                    # refuses while busy without --force
relay folder new Backend -d ./api                # folders, linked to a directory
relay workflow save dev --sessions 1,2,3         # save running sessions as a workflow
relay workflow run dev                           # start them again
relay share "API moved to /v2"                   # a note on the folder's board
relay msg codex "please review api/" --deliver   # message an agent (typed in once it waits)
relay msg you "need a decision: A or B?"         # from an agent: message the user
relay inbox --wait --from codex --timeout 600    # block until codex answers
relay inbox / relay peers / relay board          # messages, who is here, the timeline (read receipts)
relay status waiting "needs a decision"          # report status from a script
relay prompt save review "Review the diff for security issues"
relay new --ssh devbox -- claude                 # an agent on another machine
relay hooks install claude --write               # exact status + shared context
```

Remote agents get status from their notifications and output; the board and
hooks need `relay` on the remote machine, which is not available yet.

`relay` is on PATH in every Relay session (and in `~/.local/bin` after
`scripts/bundle.sh --install`). It talks to the app over a Unix socket in
`~/Library/Application Support/Relay/` that only your user can open; there is
no URL scheme, so a web page cannot run commands. Run `relay help` and
`relay workflow help` for details.

### Workflow files

Project workflows live in `<repo>/.relay/workflows/NAME.json` (commit them);
personal ones in `~/Library/Application Support/Relay/workflows/`. Agents can
write these files directly:

```json
{
  "name": "dev",
  "description": "Install, then server, tests and an agent",
  "steps": [
    { "title": "install", "command": "npm install" },
    { "title": "server", "command": "npm run dev", "waitForPrevious": true },
    { "title": "tests", "command": "npm test -- --watch" },
    { "title": "agent", "command": "claude", "directory": "packages/api", "focus": true }
  ]
}
```

### Telling your agent about it

Add this to your `CLAUDE.md` / `AGENTS.md` so agents use it:

> When running in Relay (`$RELAY_SESSION_ID` is set), start long-running
> processes (dev servers, watchers, other agents) with
> `relay new -t "<name>" -- <command>` instead of running them in the
> background, so I can see them. Use `relay read`, `relay wait` and
> `relay list` to check on them. Save repeatable setups with
> `relay workflow save`. Share findings other agents need with `relay share`,
> and ask another agent for help with `relay msg NAME "…"`.
> Run `relay help` for everything.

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
| `Sources/RelayCore` | Pure logic, no AppKit: shell marks, agent detection, the activity state machine, git worktrees and diffs, the zsh integration, the control protocol, workflows, folders, CLI parsing. Unit tested. |
| `Sources/Relay` | The AppKit/SwiftUI app: window, sidebar, inspector, launcher, panes, control socket. |
| `Sources/RelayCLI` | The `relay` command (installed as `Relay.app/Contents/Helpers/relay`). |
| `Tests/RelayCoreTests` | Swift Testing suite. |
| `scripts/bundle.sh` | Builds and ad-hoc signs `Relay.app`. |
| `scripts/make-icon.swift` | Renders the app icon from `Resources/icon-source.png`. |

The terminal emulator is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)
(MIT), rendered with Metal.

## Licence

MIT
