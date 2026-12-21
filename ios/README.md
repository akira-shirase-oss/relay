# Relay for iPhone

A native companion for Relay's Remote Control: watch every session on your
Mac, answer agents, and (with Full Control on) start agents, commands and
shells from anywhere. Same end-to-end sealed ntfy link as the web page; the
protocol lives in the package's `RemoteKit` target.

## Run it on your iPhone

1. `brew install xcodegen` (once), then `cd ios && xcodegen generate`.
2. `open RelayPhone.xcodeproj`, select the RelayPhone target ▸ Signing &
   Capabilities ▸ Team: your Apple ID (Xcode ▸ Settings ▸ Accounts to add it).
   With a free Apple ID the app runs for 7 days before Xcode must reinstall
   it; a paid developer account removes that and allows TestFlight.
3. Plug in the iPhone (Developer Mode on: Settings ▸ Privacy & Security),
   pick it as the run destination, press Run.
4. On the Mac: Relay ▸ Settings ▸ Remote Control ▸ turn on, **Pair a Phone…**,
   and turn on **Full Control** if the phone should start sessions. In the
   app, tap **Scan Pairing Code** and check the code matches.

## Screens

- **Sessions**: grouped by Needs you / Working / Running / Idle; + starts one.
- **Session**: live screen, key bar, reply box; menu: last reply, refresh, close.
- **Start**: Agent (with first prompt) / Command / Shell, in a folder, recent
  directory or any path.
- **Settings**: Mac name, pairing code, Face ID, unpair.

## Limits

- The Mac must be awake with Relay open.
- ntfy.sh's free tier allows bursts of about 60 requests, then about one per
  10 s; screens are sent only when they change, at most every 3 s while you
  look. For heavy use, run your own ntfy server.
- Background updates and Lock Screen Live Activities need Apple push (a paid
  account and a push sender); for alerts today, keep Phone Notifications on.

## Simulator end-to-end

DEBUG builds read `RELAY_TEST_LINK`, `RELAY_TEST_NO_LOCK=1` and
`RELAY_TEST_START_COMMAND` (pass them as `SIMCTL_CHILD_…`), with a test Mac
instance started with `RELAY_TEST_MODE=1 RELAY_TEST_REMOTE_LINK=… RELAY_TEST_REMOTE_FULL=1`.
