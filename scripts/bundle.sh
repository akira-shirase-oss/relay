#!/bin/bash
# Builds Relay.app (release) into ./build/Relay.app.
#   scripts/bundle.sh            build the app
#   scripts/bundle.sh --install  also copy it to ~/Applications
#   scripts/bundle.sh --open     also open it
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="0.1.0"
BUNDLE_ID="io.github.akira-shirase-oss.relay"
APP="build/Relay.app"

swift build -c release --product Relay
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Relay" "$APP/Contents/MacOS/Relay"
if [ -d "$BIN_DIR/PackageFrameworks" ] && [ -n "$(ls -A "$BIN_DIR/PackageFrameworks")" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  cp -R "$BIN_DIR/PackageFrameworks/"* "$APP/Contents/Frameworks/"
fi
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

# Ad-hoc signature: enough to run locally and to post notifications.
codesign --force --deep --sign - "$APP" >/dev/null
echo "Built $APP ($(du -sh "$APP" | cut -f1))"

for arg in "$@"; do
  case "$arg" in
    --install)
      mkdir -p "$HOME/Applications"
      rm -rf "$HOME/Applications/Relay.app"
      cp -R "$APP" "$HOME/Applications/Relay.app"
      echo "Installed ~/Applications/Relay.app"
      ;;
    --open)
      open "$APP"
      ;;
  esac
done
