#!/bin/zsh
# Builds build/Kvote-<version>.zip: Kvote for Intel and Apple silicon, with the codexbar command inside.
#   ./release.sh 1.0.0
# The command is copied from the CodexBar app on this Mac, so update that first: brew upgrade --cask codexbar
#   KVOTE_SIGN_ID="Developer ID Application: …"   sign for other Macs. Without it, only for testing here.
#   KVOTE_NOTARY_PROFILE=<name>                   let Apple check it (see: xcrun notarytool store-credentials)
set -euo pipefail
ROOT="${0:A:h}"
VERSION="${1:?usage: ./release.sh <version>}"
APP="$ROOT/build/Kvote.app"
ZIP="$ROOT/build/Kvote-$VERSION.zip"
CODEXBAR="${CODEXBAR_APP:-/Applications/CodexBar.app}"
SIGN_ID="${KVOTE_SIGN_ID:--}"

# Only the developer's own, unchanged build goes into the app.
codesign --verify --deep --strict \
  -R='anchor apple generic and certificate leaf[subject.OU] = "Y5PE65HELJ"' "$CODEXBAR"

env -u KVOTE_EXTRAS -u KVOTE_BUNDLE_ID KVOTE_ARCHS="arm64 x86_64" "$ROOT/build.sh" --no-install
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
ditto "$CODEXBAR/Contents/Helpers" "$APP/Contents/Helpers"
ditto "$ROOT/LICENSE" "$APP/Contents/Resources/licenses/Kvote.txt"
ditto "$ROOT/licenses" "$APP/Contents/Resources/licenses"

# The helpers keep CodexBar's own signature; only the app around them is signed here.
if [[ $SIGN_ID == - ]]; then
  codesign --force --sign - "$APP"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
fi
codesign --verify --deep --strict "$APP"

if [[ -n ${KVOTE_NOTARY_PROFILE:-} ]]; then
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$KVOTE_NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
fi
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
shasum -a 256 "$ZIP"
plutil -extract CFBundleShortVersionString raw "$CODEXBAR/Contents/Info.plist" | sed 's/^/CodexBar /'
[[ -n ${KVOTE_NOTARY_PROFILE:-} ]] || echo "Not checked by Apple: other Macs will refuse to open it."
