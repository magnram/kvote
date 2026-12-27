#!/bin/zsh
# Builds Kvote.app, installs it in ~/Applications and (re)starts it.
#   ./build.sh --no-install       only build build/Kvote.app
#   KVOTE_EXTRAS=<folder>         also compile <folder>/Sources and copy <folder>/Resources (see Extras.swift)
#   KVOTE_BUNDLE_ID=<id>          use another bundle id
#   KVOTE_ARCHS="arm64 x86_64"    build for these instead of only this Mac
set -euo pipefail
ROOT="${0:A:h}"
APP="$ROOT/build/Kvote.app"
DEST="$HOME/Applications/Kvote.app"

# From the macOS 27 SDK, @State is a macro, and only Xcode has its plugin. The command line tools can still build
# with an older SDK, which they often keep.
sdk_works() {
  print 'import SwiftUI\nstruct Probe: View { @State var x = 0; var body: some View { Text("\\(x)") } }' |
    xcrun swiftc -typecheck -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14" - 2>&1
}
if ! problem=$(sdk_works); then
  found=
  if [[ -z ${SDKROOT:-} ]]; then
    for sdk in "$(xcode-select -p)"/SDKs/MacOSX*.*.sdk(NnOn); do
      if SDKROOT=$sdk sdk_works >/dev/null; then found=$sdk; break; fi
    done
  fi
  if [[ -z $found ]]; then
    print -u2 -r -- "$problem"
    echo "This SDK cannot build SwiftUI apps. Install Xcode, select it with xcode-select, and build again." >&2
    exit 1
  fi
  export SDKROOT=$found
  echo "The default SDK needs Xcode. Building with ${found:t} instead."
fi

sources=("$ROOT"/Sources/Kvote/*.swift)
flags=()
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R "$ROOT"/Resources/* "$APP/Contents/Resources/"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
if [[ -n ${KVOTE_EXTRAS:-} ]]; then
  sources+=("$KVOTE_EXTRAS"/Sources/*.swift)
  flags+=(-D KVOTE_EXTRAS)
  extra_resources=("$KVOTE_EXTRAS"/Resources/*(N))
  (( ${#extra_resources} )) && cp -R "${extra_resources[@]}" "$APP/Contents/Resources/"
fi
if [[ -n ${KVOTE_BUNDLE_ID:-} ]]; then
  plutil -replace CFBundleIdentifier -string "$KVOTE_BUNDLE_ID" "$APP/Contents/Info.plist"
fi

binaries=()
for arch in ${=KVOTE_ARCHS:-$(uname -m)}; do
  binaries+=("$ROOT/build/Kvote-$arch")
  xcrun swiftc -O -swift-version 5 -parse-as-library "${flags[@]}" \
    -target "$arch-apple-macos14" \
    "${sources[@]}" -o "$ROOT/build/Kvote-$arch"
done
lipo -create "${binaries[@]}" -output "$APP/Contents/MacOS/Kvote"
rm "${binaries[@]}"
codesign --force --sign - "$APP"
if [[ ${1:-} == --no-install ]]; then echo "Built $APP"; exit 0; fi

# Copy first, so that a failure leaves the old app in place. Then stop only the installed copy.
mkdir -p "$HOME/Applications"
NEW=$(mktemp -d "$HOME/Applications/.kvote-XXXXXX")
trap 'rm -rf "$NEW"' EXIT
cp -R "$APP" "$NEW/Kvote.app"
if [[ -e $DEST ]]; then
  old=$(plutil -extract CFBundleIdentifier raw "$DEST/Contents/Info.plist" 2>/dev/null || true)
  new=$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")
  if [[ $old != $new ]]; then
    echo "$DEST is another app ($old). Move it away first." >&2
    exit 1
  fi
  pkill -f "^$DEST/Contents/MacOS/Kvote" 2>/dev/null || true
  rm -rf "$DEST"
fi
mv "$NEW/Kvote.app" "$DEST"
open "$DEST"
echo "Installed $DEST"
