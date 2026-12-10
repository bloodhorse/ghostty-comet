#!/bin/sh
# Build Ghostty-Comet. bin/ goes first in PATH: an xcrun that hands zig the CLT 15.5 sdk and the
# CLT libtool (see CLAUDE.md at the repo root for why each one exists). zig 0.15.2 is fetched into
# toolchain/ on first run.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(dirname "$here")
zigv=0.15.2
zig="$here/toolchain/zig-aarch64-macos-$zigv/zig"
if [ ! -x "$zig" ]; then
  mkdir -p "$here/toolchain"
  curl -fsSL "https://ziglang.org/download/$zigv/zig-aarch64-macos-$zigv.tar.xz" | tar xJ -C "$here/toolchain"
fi
export PATH="$here/bin:$PATH"
cd "$repo"
"$zig" build -Doptimize=ReleaseFast -Dxcframework-target=native "$@" \
  > "$here/toolchain/build.log" 2>&1 || { grep -E 'error' "$here/toolchain/build.log" | head -20; exit 1; }
echo "built: $repo/macos/build/ReleaseLocal/Ghostty.app"
