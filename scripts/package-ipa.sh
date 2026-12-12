#!/bin/sh
# Packs the unsigned Release build into MP3Player.ipa for SideStore.
#   scripts/package-ipa.sh build/Build/Products/Release-iphoneos/MP3Player.app
# The build is unsigned (CODE_SIGNING_ALLOWED=NO), so it carries no entitlements. SideStore reads the App Group
# the app and its widgets share from them: so everything gets an ad-hoc signature ("-") first, the app and the
# widget extension with their entitlements. SideStore signs it all again with your Apple ID when installing.
set -eu
APP=$1
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${2:-MP3Player.ipa}

rm -rf Payload "$OUT"
mkdir Payload
cp -R "$APP" Payload/
APP=Payload/$(basename "$APP")

# inside out: frameworks (Python's modules, Python itself), then the extension, then the app
find "$APP/Frameworks" -maxdepth 1 -name "*.framework" -print0 | xargs -0 -n 20 codesign --force --sign - --timestamp=none
for x in "$APP"/PlugIns/*.appex; do
  [ -e "$x" ] || continue
  codesign --force --sign - --timestamp=none --entitlements "$ROOT/Widgets/Widgets.entitlements" "$x"
done
codesign --force --sign - --timestamp=none --entitlements "$ROOT/MP3Player/MP3Player.entitlements" "$APP"
codesign --verify --deep --strict "$APP"
codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q application-groups || { echo "no App Group in the signature"; exit 1; }

zip -qry "$OUT" Payload
rm -rf Payload
ls -lh "$OUT"
