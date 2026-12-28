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

## The door: a windowless front over a tab (comet's half)

**Idle: nothing of Lightning's has used it since its tag `comet-front`.** The words both ends speak are written down in
`~/tower/forge/watching-movies-together/comet-film/film.md`. A windowless front runs in a tab's foreground, draws into a Core Animation remote context, and talks to comet over a unix socket. Comet
lays a view over that surface that shows the layer and passes it the keys, text, pointer and scroll.

- `macos/Sources/Features/Comet/CometFront.swift`: the listener (`$TMPDIR/comet-<pid>.sock`, one per comet
  process, unlinked at quit), one `CometConnection` per front (one connection = one view, its EOF = `down`),
  the words both ways, `CometChord` (the claims grammar: mods in any order, a key by its US-ANSI place or by
  the layout's bare character, so a claim holds under the russian layout too).
- `CometOverlay.swift`: the view, inside the surface's `SurfaceScrollView`, on top, clipped. A `CALayerHost` on
  the context, pinned to the glass, with a scroll view over it (a blank document as tall as
  `doc`; the wheel's physics stay here, only the offset crosses). Mouse, cursor, `shown` (window, occlusion,
  miniaturise, hidden ancestors), `size` (deduped, only after `announce`, which sends size, focus, shown in that
  order).
- `SurfaceView_AppKit.swift`: the two env lines (`COMET_SURFACE` = the view's uuid, `COMET_SOCKET`) before
  `ghostty_surface_new`. With a view up: `keyDown`, `performKeyEquivalent`, `keyUp`, `flagsChanged`, the
  text-input methods, `firstRect` (from the front's `caret`) and `focusDidChange` forward instead of going to
  the pty. Key order: the pull-down chord, then a claimed chord, then a ghostty binding that *performs*
  (stays comet's: tabs, splits, cmd+c/v, cmd+k), then an enabled main-menu key equivalent (stays the app's:
  cmd+h, cmd+m), then everything else goes to the front. **Performable bindings** only act when they can
  (escape is `end_search`, shift+arrows `adjust_selection`, ctrl+pgup `previous_tab`); in a bare terminal
  the key falls through to the pty. With a view up the core holds those keys instead
  (`Surface.comet_keys_held`, set through `ghostty_surface_set_comet_keys_held`; a zig change, so it takes
  `comet/build.sh`). `ghostty_surface_key` then returns false for them and swift forwards them to the front.
  Nothing from the keyboard reaches the pty while a view is up. The IME runs only by one rule (marked text, or no cmd/ctrl/left
  option and not a named key); every text/marked/unmark it makes carries the `seq` of its key. A key-up goes
  to the front only if its down did. The terminal layer's opacity is 0 while covered.
- **The pull-down chord is shift+cmd+escape**, hardcoded (`CometFront.pullDown`): comet drops the view and
  closes the socket on its own, for a front that hangs.
- **`close` comes from a gone check, with deinit as the fallback**, sent once either way. When the overlay
  leaves its window, `CometConnection.scheduleGoneCheck` waits ghostty's undo-timeout + 1 s (a closed
  surface stays restorable with cmd+z for that long). If no terminal window then holds the surface (mounted,
  in an inline tab, or in a window that's only hidden), it sends `close`. Deinit alone wasn't enough: a closed
  SurfaceView can stay alive indefinitely (see the open holder below), and then neither close nor SIGHUP
  came, which left an invisible front owning its session. After `quit` (willTerminate) nothing else goes out.
- Test without touching his comet: `comet/test-copy.sh` makes `comet/toolchain/Ghostty-Comet-Test.app`
  (`com.mitchellh.ghostty.comettest`, its own config that includes comet's). `comet/fake-front/build.sh`
  builds the stand-in front (`comet/toolchain/fake-front`). It logs every line to `/tmp/comet-fake-front/<pid>.log`
  and takes commands from the fifo next to it (header of `comet/fake-front/main.swift`). For a swift-only
  change, `xcodebuild -target Ghostty -configuration ReleaseLocal -arch arm64` in `macos/` rebuilds in about
  40 s, against the xcframework the last `comet/build.sh` left behind.

### gotchas

- The test copy is a stranger to hyprshit: it opens on esc on mon 1 (his screen). `shit focus <wid>` then
  `shit move [` gets it to `[`, and `shit ws comet` puts his screen back.
- Ghostty's AppleScript drives the test copy without stealing focus: `input text`/`send key "enter"` start
  a program in a terminal, and `perform action "new_tab"`, `"goto_tab:1"`, `"new_split:right"`,
  `"close_surface"` drive tabs and splits. `send key` goes straight to `ghostty_surface_key`, so it never tests
  the AppKit key path: real keys need the app frontmost (System Events `keystroke … using {…}`; its
  modifiers do arrive as flagsChanged).
- System Events' `set visible of process … to false/true` hides and shows the test copy (`shown`) without focus.
- A first click on an unfocused split only moves focus (ghostty's `localEventLeftMouseDown` consumes it), and
  that holds over a front's view too. The front sees mouse only from the second click on.
- A split rebuilds the `SurfaceScrollView` (SwiftUI makes a new one), so the overlay follows the surface:
  the new one adopts `surfaceView.cometOverlay` in its init. The front sees a `shown` false/true blip.
- **A closed surface has to be freed, or its pty never hangs up.** Two holders are cut: the mounted inline
  tab's entry in `inlineTabs` is kept empty (`inlineMount`; a stale copy held every surface closed in that
  tab), and the strip gets `InlineTabTitle`s (a weak title source), not SurfaceViews (SwiftUI keeps a view's
  last data until its next update). **Still open:** with two or more tabs, a surface closed in a tab that was
  switched away from and back stays alive, shell and all, until the next tab switch. A plain `sleep` shows
  it too, so it isn't the front's view. One tab, or no round trip, frees it within ghostty's undo-timeout
  (5 s, ghostty keeps a closed surface alive that long for cmd+z). To check, run a `sleep N` in a split,
  close it, and `pgrep -fl "sleep N"`.
- With the view up, ghostty's url tooltip from a link hovered just before stays on top: `cometRaise` clears
  `hoverUrl`.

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
