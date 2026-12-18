#!/bin/bash
# Starts the virtual desktop, the shared browser and the noVNC viewer.
set -euo pipefail
: "${RELAY_VNC_PASSWORD:?set by Relay}"
Xvfb :99 -screen 0 1440x900x24 -nolisten tcp &
sleep 0.5
fluxbox >/dev/null 2>&1 &
mkdir -p "$HOME/.vnc"
x11vnc -storepasswd "$RELAY_VNC_PASSWORD" "$HOME/.vnc/pass" >/dev/null
x11vnc -display :99 -rfbauth "$HOME/.vnc/pass" -localhost -forever -shared -quiet -rfbport 5900 &
websockify --web /usr/share/novnc 6080 127.0.0.1:5900 >/dev/null 2>&1 &
# One Chromium for both the agent and the user; its profile (logins) lives in
# the sandbox's own home volume, never the Mac's browser.
chromium --no-first-run --no-default-browser-check --user-data-dir="$HOME/browser-profile" \
  --remote-debugging-address=127.0.0.1 --remote-debugging-port=9222 \
  --window-position=0,0 --window-size=1440,900 about:blank >/dev/null 2>&1 &
exec sleep infinity
