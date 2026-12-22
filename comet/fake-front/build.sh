#!/bin/sh
# builds the fake front into comet/toolchain/fake-front (gitignored), signed with bekh's dev cert
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out="$(dirname "$here")/toolchain/fake-front"
mkdir -p "$(dirname "$out")"
swiftc -O -swift-version 5 -target arm64-apple-macos15.0 "$here/main.swift" \
  -framework AppKit -framework QuartzCore -o "$out"
codesign -f -s "Apple Development: n3xstranger@gmail.com (6M637ZXCXR)" --identifier com.bekh.comet.fakefront "$out"
echo "built: $out"
