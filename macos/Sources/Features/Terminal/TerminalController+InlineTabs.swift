import Cocoa
import SwiftUI
import GhosttyKit

// cool-fork: inline tabs. With window decorations off macOS refuses native tabs, so a
// TerminalController keeps its tabs itself: `inlineTabs` holds one surface tree per tab
// and `surfaceTree` is the mounted one (its own entry is kept empty while it's mounted, so a
// closed surface isn't held alive). `inlineTabs` is empty while there's a single tab,
// which is also what hides the strip.

extension TerminalController {
    /// No titlebar, no native tabs: this is exactly when the tabs move inside.
    var inlineTabsEnabled: Bool { !ghostty.config.windowDecorations }

    /// One title source per tab, in order. Empty when there's only one tab.
    var inlineTabSurfaces: [Ghostty.SurfaceView] {
        inlineTabs.enumerated().compactMap { i, tab in
            (i == inlineActive ? surfaceTree : tab.tree).root?.leftmostLeaf()
        }
    }

    func inlineNewTab(withBaseConfig base: Ghostty.SurfaceConfiguration?) {
        guard let app = ghostty.app else { return }
        let view = Ghostty.SurfaceView(app, baseConfig: base)
        if inlineTabs.isEmpty {
            inlineTabs = [InlineTab(tree: surfaceTree)]
            inlineActive = 0
        }
        let at = inlineActive + 1
        inlineTabs.insert(InlineTab(tree: .init(view: view)), at: at)
        inlineSelect(at)
    }

    func inlineSelect(_ i: Int) {
        guard i >= 0, i < inlineTabs.count, i != inlineActive else { return }
        inlineTabs[inlineActive].tree = surfaceTree
        inlineMount(i, from: focusedSurface)
    }

    /// Close the mounted tab and mount a neighbour. False when it's the last tab, so the
    /// caller closes the window the stock way.
    @discardableResult
    func inlineCloseActive() -> Bool {
        guard inlineTabs.count > 1 else { return false }
        inlineTabs.remove(at: inlineActive)
        inlineMount(min(inlineActive, inlineTabs.count - 1), from: nil)
        return true
    }

    /// Goto with ghostty's goto_tab encoding: 1-based index, or the previous/next/last specials.
    func inlineGoto(_ tabIndex: Int32) {
        let count = inlineTabs.count
        guard count > 1 else { return }
        let target: Int
        switch tabIndex {
        case GHOSTTY_GOTO_TAB_PREVIOUS.rawValue: target = (inlineActive - 1 + count) % count
        case GHOSTTY_GOTO_TAB_NEXT.rawValue: target = (inlineActive + 1) % count
        case GHOSTTY_GOTO_TAB_LAST.rawValue: target = count - 1
        default:
            guard tabIndex >= 1 else { return }
            target = min(Int(tabIndex) - 1, count - 1)
        }
        inlineSelect(target)
    }

    func inlineMove(by amount: Int) {
        let count = inlineTabs.count
        guard count > 1, amount != 0 else { return }
        let to = ((inlineActive + amount) % count + count) % count
        inlineTabs[inlineActive].tree = surfaceTree
        let tab = inlineTabs.remove(at: inlineActive)
        inlineTabs.insert(tab, at: to)
        inlineActive = to
    }

    /// A surface in a tab that isn't mounted went away (its shell exited): drop that tab.
    @objc func inlineSurfaceDidClose(_ notification: Notification) {
        guard inlineTabs.count > 1,
              let target = notification.object as? Ghostty.SurfaceView,
              !surfaceTree.contains(target),
              let i = inlineTabs.indices.first(where: { $0 != inlineActive && inlineTabs[$0].tree.contains(target) })
        else { return }
        inlineTabs.remove(at: i)
        if i < inlineActive { inlineActive -= 1 }
        if inlineTabs.count == 1 { inlineTabs = [] ; inlineActive = 0 }
    }

    private func inlineMount(_ i: Int, from old: Ghostty.SurfaceView?) {
        inlineActive = i
        surfaceTree = inlineTabs[i].tree
        // the mounted tab lives in surfaceTree alone: a copy kept here would hold every surface closed in it
        // (a split's cmd+w) alive, pty and all, until the next tab switch
        inlineTabs[i].tree = .init()
        if inlineTabs.count == 1 {
            inlineTabs = []
            inlineActive = 0
        }
        guard let view = surfaceTree.root?.leftmostLeaf() else { return }
        focusedSurfaceDidChange(to: view)
        DispatchQueue.main.async {
            Ghostty.moveFocus(to: view, from: old)
        }
    }
}
