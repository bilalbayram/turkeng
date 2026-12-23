import SwiftUI

/// Scroll-driven edge mask for a list underlapping the palette's floating header and bottom bar.
/// Rows soften as they approach a floating bar, ghost beneath it, and vanish at the window edge.
struct EdgeDissolveMask: ViewModifier {
    private let topFade: CGFloat = Theme.Size.headerHeight + Theme.Size.headerPadding + 32
    private let bottomFade: CGFloat = Theme.Size.bottomBarHeight + 28
    private static let topMinAlpha: CGFloat = 0.15
    private static let bottomMinAlpha: CGFloat = 0.25

    @State private var topDistance: CGFloat = 0
    @State private var bottomDistance: CGFloat = 0
    @State private var canScroll = false

    private struct ScrollState: Equatable {
        var top: CGFloat
        var bottom: CGFloat
        var canScroll: Bool
    }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: ScrollState.self) { geo in
                let visible = geo.containerSize.height - geo.contentInsets.top - geo.contentInsets.bottom
                return ScrollState(
                    top: geo.contentOffset.y + geo.contentInsets.top,
                    bottom: geo.contentSize.height + geo.contentInsets.bottom
                        - geo.containerSize.height - geo.contentOffset.y,
                    canScroll: geo.contentSize.height > visible + 1
                )
            } action: { _, new in
                topDistance = max(0, new.top)
                bottomDistance = max(0, new.bottom)
                canScroll = new.canScroll
            }
            .mask(
                // Spans the scroll view's full frame so safe-area insets don't shift the fade onto at-rest rows.
                GeometryReader { geo in
                    LinearGradient(
                        stops: stops(height: geo.size.height),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .ignoresSafeArea()
            )
    }

    private func stops(height: CGFloat) -> [Gradient.Stop] {
        guard canScroll, height > 0 else { return [.init(color: .black, location: 0)] }
        let topAlpha = 1 - (1 - Self.topMinAlpha) * min(topDistance / topFade, 1)
        let bottomAlpha = 1 - (1 - Self.bottomMinAlpha) * min(bottomDistance / bottomFade, 1)
        let topFraction = min(0.45, topFade / height)
        let bottomFraction = min(0.45, bottomFade / height)
        return [
            .init(color: .black.opacity(0), location: 0),
            .init(color: .black.opacity(topAlpha), location: topFraction / 2),
            .init(color: .black, location: topFraction),
            .init(color: .black, location: 1 - bottomFraction),
            .init(color: .black.opacity(bottomAlpha), location: 1 - bottomFraction / 2),
            .init(color: .black.opacity(0), location: 1)
        ]
    }
}

extension View {
    /// Attach to a `ScrollView` before `thinScrollbar()` so the scrollbar overlay stays unmasked.
    func edgeDissolve() -> some View {
        modifier(EdgeDissolveMask())
    }
}
