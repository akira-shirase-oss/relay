#!/bin/bash
# Builds Relay.app (release) into ./build/Relay.app.
#   scripts/bundle.sh            build the app
#   scripts/bundle.sh --install  also copy it to ~/Applications
#   scripts/bundle.sh --open     also open it
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="$(tr -d '[:space:]' < VERSION)"
BUNDLE_ID="io.github.akira-shirase-oss.relay"
APP="build/Relay.app"

swift build -c release --product Relay
swift build -c release --product RelayCLI
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN_DIR/Relay" "$APP/Contents/MacOS/Relay"
# The `relay` command. It lives in Helpers because "relay" and "Relay"
# are the same name on a case-insensitive disk.
cp "$BIN_DIR/RelayCLI" "$APP/Contents/Helpers/relay"
if [ -d "$BIN_DIR/PackageFrameworks" ] && [ -n "$(ls -A "$BIN_DIR/PackageFrameworks")" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  cp -R "$BIN_DIR/PackageFrameworks/"* "$APP/Contents/Frameworks/"
fi
# The sandbox image's build files (relay sandbox build).
cp -R Resources/sandbox "$APP/Contents/Resources/sandbox"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Relay</string>
  <key>CFBundleDisplayName</key><string>Relay</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key><string>Relay</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

# Sign with an Apple Development (or Developer ID) certificate when this Mac
# has one: macOS only allows notifications for signed apps. Otherwise ad-hoc.
IDENTITY="${RELAY_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p;s/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)}"
if [ -n "$IDENTITY" ]; then
  codesign --force --deep --options runtime --sign "$IDENTITY" "$APP" >/dev/null
  echo "Signed with: $IDENTITY"
else
  codesign --force --deep --sign - "$APP" >/dev/null
  echo "Signed ad-hoc (no Apple Development certificate: macOS will refuse Relay's own notifications; a fallback is used)"
fi
echo "Built $APP ($(du -sh "$APP" | cut -f1))"

for arg in "$@"; do
  case "$arg" in
    --install)
      mkdir -p "$HOME/Applications"
      rm -rf "$HOME/Applications/Relay.app"
      cp -R "$APP" "$HOME/Applications/Relay.app"
      echo "Installed ~/Applications/Relay.app"
      # Make `relay` available in every terminal, not only inside Relay.
      if [ -d "$HOME/.local/bin" ]; then
        ln -sf "$HOME/Applications/Relay.app/Contents/Helpers/relay" "$HOME/.local/bin/relay"
        echo "Linked ~/.local/bin/relay"
      fi
      ;;
    --open)
      open "$APP"
      ;;
  esac
done
