#!/bin/sh
# A test copy of the fresh build, beside bekh's Comet and never over it: comet/toolchain/Ghostty-Comet-Test.app
# (gitignored, out of syncthing), its own bundle id (so hyprshit doesn't file it on his comet workspace and its
# saved state is its own), its own config (comet's, included whole, plus test-config-extra if present), its own
# socket by itself ($TMPDIR/comet-<pid>.sock). Launch: open -n comet/toolchain/Ghostty-Comet-Test.app
set -eu
here=$(cd "$(dirname "$0")" && pwd)
src="$(dirname "$here")/macos/build/ReleaseLocal/Ghostty.app"
dst="$here/toolchain/Ghostty-Comet-Test.app"
id=com.mitchellh.ghostty.comettest
sign="Apple Development: n3xstranger@gmail.com (6M637ZXCXR)"
pb=/usr/libexec/PlistBuddy
conf="$here/toolchain/test-config"

if pgrep -f "$dst/Contents/MacOS/ghostty-bin" >/dev/null; then
  echo "the test copy is running; quit it first." >&2; exit 1
fi
[ -d "$dst" ] && trash "$dst"
ditto "$src" "$dst"

mv "$dst/Contents/MacOS/ghostty" "$dst/Contents/MacOS/ghostty-bin"
cat > "$dst/Contents/MacOS/ghostty" <<EOF
#!/bin/sh
exec "\$(dirname "\$0")/ghostty-bin" --config-default-files=false --config-file="$conf" "\$@"
EOF
chmod +x "$dst/Contents/MacOS/ghostty"
{
  echo "config-file = $HOME/.config/ghostty-comet/config"
  [ -f "$here/test-config-extra" ] && cat "$here/test-config-extra"
  true
} > "$conf"

plist="$dst/Contents/Info.plist"
$pb -c "Set :CFBundleIdentifier $id" "$plist"
$pb -c "Set :CFBundleName Ghostty-Comet-Test" "$plist"
$pb -c "Set :CFBundleDisplayName Ghostty-Comet-Test" "$plist"

ent=$(mktemp -t comet-ent).plist
codesign -d --entitlements "$ent" --xml "$src" 2>/dev/null
find "$dst/Contents/Frameworks" "$dst/Contents/PlugIns" -maxdepth 1 \( -name '*.framework' -o -name '*.plugin' -o -name '*.appex' \) \
  -exec codesign -f -s "$sign" {} \; 2>/dev/null
codesign -f -s "$sign" --entitlements "$ent" "$dst/Contents/MacOS/ghostty-bin"
codesign -f -s "$sign" --identifier "$id" --entitlements "$ent" "$dst"
trash "$ent"
echo "test copy: $dst ($id)"
