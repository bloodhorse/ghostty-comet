#!/bin/sh
# Turn the fresh build into /Applications/Ghostty-Comet.app: own bundle id, a wrapper that
# feeds it the comet config and nothing else, signed with bekh's dev cert.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
src="$(dirname "$here")/macos/build/ReleaseLocal/Ghostty.app"
dst=/Applications/Ghostty-Comet.app
id=com.mitchellh.ghostty.comet
sign="Apple Development: n3xstranger@gmail.com (6M637ZXCXR)"
pb=/usr/libexec/PlistBuddy

if pgrep -f "$dst/Contents/MacOS/ghostty-bin" >/dev/null; then
  echo "Ghostty-Comet is running; quit it first." >&2; exit 1
fi
[ -d "$dst" ] && trash "$dst"
ditto "$src" "$dst"

mv "$dst/Contents/MacOS/ghostty" "$dst/Contents/MacOS/ghostty-bin"
cp "$here/app-wrapper/ghostty" "$dst/Contents/MacOS/ghostty"
chmod +x "$dst/Contents/MacOS/ghostty"

plist="$dst/Contents/Info.plist"
$pb -c "Set :CFBundleIdentifier $id" "$plist"
$pb -c "Set :CFBundleName Ghostty-Comet" "$plist"
$pb -c "Set :CFBundleDisplayName Ghostty-Comet" "$plist"

# entitlements off the build, nested code first, the bundle last.
ent=$(mktemp -t comet-ent).plist
codesign -d --entitlements "$ent" --xml "$src" 2>/dev/null
find "$dst/Contents/Frameworks" "$dst/Contents/PlugIns" -maxdepth 1 \( -name '*.framework' -o -name '*.plugin' -o -name '*.appex' \) \
  -exec codesign -f -s "$sign" {} \; 2>/dev/null
codesign -f -s "$sign" --entitlements "$ent" "$dst/Contents/MacOS/ghostty-bin"
codesign -f -s "$sign" --identifier "$id" --entitlements "$ent" "$dst"
trash "$ent"
echo "installed: $dst ($id)"
