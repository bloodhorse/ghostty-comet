# ghostty-comet

Ghostty 1.3.1, forked and frozen, shipped as **Ghostty-Comet** (`/Applications/Ghostty-Comet.app`,
`com.mitchellh.ghostty.comet`). The point of the fork is to put kitty-style tabs inside a naked window.
macOS only allows native tabs when the window has decorations, and bekh runs without decorations, so
stock ghostty there means no tabs or a multiplexer like herdr in between. Comet keeps one window,
holds the tabs itself, and draws a quiet strip at the bottom.

The build is frozen on purpose: nobody rebases this on upstream. Sparkle is cut out of the code
(`AppDelegate.swift`, `startUpdater()` commented), so it never replaces itself.

## layout

This repo is ghostty itself: a clone of v1.3.1, with our work on branch `cool`, pushed to
`bloodhorse/ghostty-comet` (a github fork of ghostty-org/ghostty). Everything of ours that isn't a
patch to ghostty lives in `comet/`:

```
comet/build.sh       build the fork (fetches zig 0.15.2 into comet/toolchain/ on first run)
comet/install.sh     fresh build -> /Applications/Ghostty-Comet.app, renamed, wrapped, signed
comet/bin/           the shims build.sh puts first in PATH: xcrun, libtool (see gotchas)
comet/app-wrapper/   Comet's main executable: a sh wrapper that feeds ghostty-bin the comet config
comet/mock/          the approved html mock of the strip (its pngs are local only: private chat)
comet/toolchain/     zig + build/run logs; gitignored and in .stglobalignore
```

Config lives in the config repo, not here: `~/.config/ghostty-comet` → `~/tower/forge/ghostty/comet`.
It includes Fun's whole config (`~/.config/ghostty-fun-home/ghostty/config`), so the look is Fun's,
and adds only the tab keys. Desk: hyprshit `alt-r` opens Comet, which lives on the `comet` workspace
on the Mi Monitor (`hyprshit/config/{keys,rules,workspaces}`).

Rebuild and reinstall: quit Comet, then `comet/build.sh && comet/install.sh`. install trashes the old bundle,
and Launch Services went on resolving the bundle id to the copy in the trash, which killed alt-r; install
re-registers the new one at the end now. a script that waits for Comet to quit and then installs must not carry
Comet's path in its own argv: install's `pgrep -f` sees that shell and refuses.

cmd+o/a scroll through `scroll_wheel:N` (`Binding.zig`, `Surface.zig`), the fork's own action: N notches of
the real wheel, routed by ghostty like a real wheel (reports into an app with the mouse, scrollback otherwise).

## the tabs

- `macos/Sources/Features/Terminal/TerminalController+InlineTabs.swift`: the model. `inlineTabs`
  holds one surface tree per tab, and the mounted tab's tree is `surfaceTree`, so its entry in the
  array is stale until you switch away. The array is empty while there's one tab, and that's also
  what hides the strip. Inline mode is on exactly when `window-decoration` is off.
- `InlineTabStrip.swift` is the strip: glass (terminal bg × background-opacity), lowercase titles,
  a bare path shrinks to its last component, max 28 chars, digits at 0.76em ≈ x-height, the
  active title in `cursor-color`, and a 1pt comet line (`matchedGeometryEffect`) that springs
  between tabs. Font, size and left padding come from the config.
- `src/config/c_get.zig` teaches the C getter `TerminalColor`, `RepeatableString` (first entry)
  and `WindowPadding` (top_left), so swift can read `cursor-color`, `font-family` and
  `window-padding-x`. The getters are in `Ghostty.Config.swift`.
- Every new tab goes through `TerminalController.newTab(...)`, and the inline branch sits there.

### gotchas: stock ghostty has several "no native tabs" roads, all of them had to be cut

- `Ghostty.App.swift newTab`: a hard `guard config.windowDecorations` that pops a
  "Tabs are disabled" alert before the request ever reaches the controller. Removed.
- `Ghostty.App.swift gotoTab/moveTab`: a "performability" guard that counts
  `window.tabGroup.windows`. With zero native tabs the keybind returns false and never fires.
  Inline tabs are counted too now.
- **Closing has two roads.** `TerminalController.closeSurface` is overridden: when the root
  surface closes (the shell exited) it calls `closeWindow` directly, bypassing
  `replaceSurfaceTree`/`closeTabImmediately`. Before it learned about inline tabs, an `exit` in any
  tab killed the whole window.
- A shell exiting in a background tab: the base controller ignores it (the surface isn't in
  `surfaceTree`), so `inlineSurfaceDidClose` listens to `ghosttyCloseSurface` itself.

## gotchas: building on xcode 27 (macOS 27 SDK, zig 0.15.2)

- **The macOS 27 SDK's `libSystem.tbd` lists only `arm64e` targets.** zig links plain arm64 and
  finds no symbols at all (`_malloc`, `_fork`, `__availability_version_check`… undefined), even
  in its own build runner. `comet/bin/xcrun` answers exactly `--sdk macosx --show-sdk-path`
  with the CLT `MacOSX15.5.sdk` and passes everything else to the real xcrun.
- **xcode 27's `libtool` drops zig's archive members** ("64-bit mach-o not 8-byte aligned") with
  only a warning, so libghostty-fat.a ends up without ghostty, and the app link fails with
  `_ghostty_*` undefined. `comet/bin/libtool` → CLT libtool (cctools-1024.3).
  `LibtoolStep.zig` gained `-no_warning_for_no_symbols` partly to bust zig's cache of the bad
  step. Remember that trick: zig caches Run steps by args, not by PATH.
- **The Metal Toolchain can't be had.** `xcodebuild -downloadComponent MetalToolchain` fails with
  `Failed fetching catalog` (also via sudo) and still **exits 0**, and apple doesn't publish a
  separate dmg for 27. So the shaders compile at launch: `SharedDeps.zig` embeds
  `shaders.metal` source instead of a metallib, and `metal/shaders.zig initLibrary` uses
  `newLibraryWithSource`.
- `-Dxcframework-target=native` skips the iOS slice (it would want metal for iOS too).
- `zig build` hides xcodebuild's real error. Run `xcodebuild -target Ghostty -configuration
  ReleaseLocal -arch arm64` in `macos/` to see it.
- Testing a binary launched from a Claude Bash tool inherits that env (`SHELL=bash`). Pass
  `SHELL=/bin/zsh`, or launch with `open -b com.mitchellh.ghostty.comet`.
