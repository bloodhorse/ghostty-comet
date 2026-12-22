import SwiftUI
import Combine

// cool-fork: kitty-style tabs inside the window, for when there's no titlebar to hold
// native ones. one window, an array of surface trees, a strip at the bottom. the look is
// the approved mock in forge/ghostty-cool-fork/mock: glass, lowercase titles, digits at
// x-height, the active title in the cursor colour with a thin comet line under it that
// springs from tab to tab.

/// One inline tab. The active tab's tree lives in `surfaceTree`; its entry here is empty
/// while it's mounted and filled in again when the tab is switched away from.
struct InlineTab: Identifiable {
    let id = UUID()
    var tree: SplitTree<Ghostty.SurfaceView>
}

/// Everything the strip needs from the config, read once per render.
struct InlineTabStyle {
    let fontFamily: String?
    let fontSize: CGFloat
    let accent: Color
    let foreground: Color
    let background: Color
    let backgroundOpacity: Double
    let paddingX: CGFloat

    init(_ config: Ghostty.Config) {
        fontFamily = config.fontFamily
        fontSize = CGFloat(config.fontSize) * 0.88
        foreground = config.foregroundColor
        accent = config.cursorColor ?? config.foregroundColor
        background = config.backgroundColor
        backgroundOpacity = config.backgroundOpacity
        paddingX = CGFloat(config.windowPaddingX)
    }

    func font(_ size: CGFloat) -> Font {
        if let fontFamily { return .custom(fontFamily, size: size) }
        return .system(size: size, design: .monospaced)
    }

    var height: CGFloat { fontSize * 2.5 }
}

/// A tab's title, following its surface without holding it: SwiftUI keeps a view's last data around until its
/// next update, and a surface held there (the tab's first split, closed) kept its pty alive with it.
final class InlineTabTitle: ObservableObject, Identifiable {
    let id: UUID
    @Published private(set) var title: String
    private var sub: AnyCancellable?

    init(_ surface: Ghostty.SurfaceView) {
        id = surface.id
        title = surface.title
        sub = surface.$title.sink { [weak self] t in self?.title = t }
    }
}

struct InlineTabStrip: View {
    /// One title source per tab: the surface the tab is named after.
    let surfaces: [InlineTabTitle]
    let active: Int
    let style: InlineTabStyle
    let select: (Int) -> Void

    /// What the strip shows as active. Follows `active` through a spring, so the comet
    /// animates without dragging the terminal swap into the same transaction.
    @State private var shown: Int = -1
    @Namespace private var ns

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: style.fontSize * 2.4) {
            ForEach(Array(surfaces.enumerated()), id: \.element.id) { i, surface in
                InlineTabLabel(
                    surface: surface,
                    index: i,
                    isActive: i == (shown < 0 ? active : shown),
                    style: style,
                    ns: ns)
                .contentShape(Rectangle())
                .onTapGesture { select(i) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, style.paddingX)
        .frame(height: style.height)
        .padding(.bottom, style.fontSize * 0.7)
        .frame(maxWidth: .infinity)
        .background(style.background.opacity(style.backgroundOpacity))
        .onAppear { shown = active }
        .onChange(of: active) { new in
            withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) { shown = new }
        }
    }
}

private struct InlineTabLabel: View {
    @ObservedObject var surface: InlineTabTitle
    let index: Int
    let isActive: Bool
    let style: InlineTabStyle
    let ns: Namespace.ID

    /// Lowercase, and a bare path shrinks to its last component: three tabs of
    /// `~/tower/forge/…` say nothing.
    private var title: String {
        var t = surface.title.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { t = "shell" }
        if t.contains("/"), !t.contains(" ") { t = (t as NSString).lastPathComponent }
        // monospace, so trimming by characters is honest; the comet hugs the text this way.
        if t.count > 28 { t = String(t.prefix(27)) + "…" }
        return t.lowercased()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: style.fontSize * 0.38) {
            Text("\(index + 1)")
                .font(style.font(style.fontSize * 0.76))
                .foregroundColor(isActive ? style.accent.opacity(0.55) : style.foreground.opacity(0.6))

            Text(title)
                .font(style.font(style.fontSize))
                .lineLimit(1)
                .fixedSize()
                .foregroundColor(isActive ? style.accent : style.foreground)
                .shadow(color: isActive ? style.accent.opacity(0.18) : .clear, radius: 6)
                .overlay(alignment: .bottom) {
                    if isActive {
                        comet
                            .matchedGeometryEffect(id: "comet", in: ns)
                    }
                }
        }
        .opacity(isActive ? 1 : 0.5)
    }

    /// The thin tapered line under the active title.
    private var comet: some View {
        Capsule()
            .fill(LinearGradient(
                stops: [
                    .init(color: style.accent.opacity(0), location: 0),
                    .init(color: style.accent, location: 0.3),
                    .init(color: style.accent, location: 0.7),
                    .init(color: style.accent.opacity(0), location: 1),
                ],
                startPoint: .leading,
                endPoint: .trailing))
            .frame(height: 1)
            .padding(.horizontal, -style.fontSize * 0.5)
            .shadow(color: style.accent.opacity(0.35), radius: 4)
            .offset(y: style.fontSize * 0.42)
    }
}
