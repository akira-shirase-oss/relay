# Relay: agent instructions

Relay is a native macOS terminal (Swift 6, AppKit + SwiftUI, SwiftTerm) for
running command-line coding agents. Read `README.md` first.

## Rules

- **Light first.** No Electron/web views, no built-in AI, no accounts, no
  telemetry, no network calls. New dependencies need a strong reason.
- **Budgets** (check after UI changes), measured with `footprint -p <pid>`:
  release app under 15 MB; launch under 200 ms; idle with one session under
  60 MB; **10 sessions under 60 MB** with normal output (39 MB measured), and
  under 150 MB with every scrollback full (120 MB measured). Only on-screen
  panes use Metal: a Metal view costs ~25 MB, a hidden Core Text one ~1.4 MB
  (10 sessions all on Metal measured 290 MB). Scrollback is 5,000 lines. No
  per-output-batch work beyond `OutputClock.touch()`.
- **Logic goes in `RelayCore`** with tests; `Sources/Relay` stays thin glue.
  The activity rules live in `ActivityTracker` and are driven by explicit
  timestamps; never read the clock inside it.
- **Terminal output is untrusted.** Clean text from programs (titles,
  notifications, status) before showing it outside the grid
  (`PaneDelegate.clean`).
- **Shell integration never edits user dotfiles.** It works through
  `ZDOTDIR` injection only, and must tolerate prompt themes that emit their
  own OSC 133 marks (powerlevel10k does).
- Swift 6 language mode; keep the build free of warnings in our sources.
- Light animations only: no infinite or decorative animation.
- **The control socket is the only way in.** Owner-only (0600, `getpeereid`
  checked), close-on-exec, one request per connection. Never add a URL scheme
  or network listener that can run commands.
- Automated runs (`RELAY_SNAPSHOT_DIR`, `RELAY_TEST_MODE=1`) use a separate
  settings domain (`AppDefaults`) and post no notifications; never test against
  the user's folders or recents.

## Verify

```sh
swift test
scripts/bundle.sh
RELAY_SNAPSHOT_DIR=/tmp/relay-snaps build/Relay.app/Contents/MacOS/Relay
```

End to end (the app and the `relay` command over a private socket):

```sh
S=$(mktemp -d); RELAY_SOCKET=$S/r.sock RELAY_TEST_MODE=1 build/Relay.app/Contents/MacOS/Relay $S & 
RELAY_SOCKET=$S/r.sock build/Relay.app/Contents/Helpers/relay new -- 'echo hi'   # then list/read/wait/close
```

The snapshot command runs a scripted tour (shell, pretend agent, split,
inspector, launcher), writes a PNG of the window plus each pane's screen text
per step into the folder, then quits. Terminal text is drawn with Metal, so it
is in the `.txt` files, not the PNGs. Notifications are off in this mode.

## Git

Remote: `git@github-learning:akira-shirase-oss/relay.git` (the SSH alias sets
the akira-shirase-oss identity). Never push with the default `gh` login.
