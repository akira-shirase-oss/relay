#!/bin/bash
# Publishes a signed Relay release that installed apps offer as an update.
#   scripts/release.sh 0.3.0
set -euo pipefail
cd "$(dirname "$0")/.."
NEW="${1:?usage: scripts/release.sh X.Y.Z}"
[[ "$NEW" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must be X.Y.Z"; exit 1; }
KEY="$HOME/.config/akira-vault/relay/update_signing_key"
PUB="$(sed -n 's/.*publicKey = "\(.*\)".*/\1/p' Sources/RelayCore/Updates.swift)"
[ -f "$KEY" ] || { echo "signing key missing: $KEY"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "commit or stash changes first"; exit 1; }
[ "$(git rev-parse --abbrev-ref HEAD)" = main ] || { echo "release from main"; exit 1; }
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "push main first"; exit 1; }
if git rev-parse -q --verify "refs/tags/v$NEW" >/dev/null; then echo "v$NEW already exists"; exit 1; fi

PREV="$(git describe --tags --abbrev=0 2>/dev/null || true)"
echo "$NEW" > VERSION
git commit -q -m "Release $NEW" -- VERSION
git tag -a "v$NEW" -m "Relay $NEW"

swift test 2>&1 | tail -1
scripts/bundle.sh
rm -f build/Relay.zip build/Relay.zip.sig
ditto -c -k --sequesterRsrc --keepParent build/Relay.app build/Relay.zip
swift scripts/sign-update.swift sign build/Relay.zip "$KEY" > build/Relay.zip.sig
# Never publish something the app itself would refuse.
swift scripts/sign-update.swift verify build/Relay.zip build/Relay.zip.sig "$PUB"

git push -q origin main "v$NEW"
NOTES="$(git log --format='- %s' ${PREV:+$PREV..}HEAD~1 | grep -v '^- Release ' | head -40)"
GH_CONFIG_DIR="$HOME/.config/gh-akira" gh release create "v$NEW" build/Relay.zip build/Relay.zip.sig \
  --repo akira-shirase-oss/relay --title "Relay $NEW" --notes "${NOTES:-Relay $NEW}"
echo "Released Relay $NEW: installed apps will offer it."
