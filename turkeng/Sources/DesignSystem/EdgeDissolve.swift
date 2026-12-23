import SwiftUI

/// Scroll-driven edge mask for a list underlapping the palette's floating header and bottom bar.
/// Rows soften as they approach a floating bar, ghost beneath it, and vanish at the window edge.
struct EdgeDissolveMask: ViewModifier {
    let topInset: CGFloat
    let bottomInset: CGFloat

    private var topFade: CGFloat { topInset + 28 }
    private var bottomFade: CGFloat { bottomInset + 28 }
    /// Fixed scroll-distance ramp decoupled from tall expanded headers so rows fade quickly as they enter the editor.
    private static let topEaseRamp: CGFloat = 44
    private static let bottomEaseRamp: CGFloat = 56
    private static let topMinAlpha: CGFloat = 0.04
    private static let bottomMinAlpha: CGFloat = 0.20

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
            .mask {
                if canScroll {
                    // Spans the scroll view's full frame so safe-area insets don't shift the fade onto at-rest rows.
                    GeometryReader { geo in
                        LinearGradient(
                            stops: stops(height: geo.size.height),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .ignoresSafeArea()
                } else {
                    Rectangle()
                        .ignoresSafeArea()
                }
            }
    }

    private func stops(height: CGFloat) -> [Gradient.Stop] {
        guard canScroll, height > 0 else { return [.init(color: .black, location: 0)] }
        let topProgress = min(topDistance / Self.topEaseRamp, 1)
        let bottomProgress = min(bottomDistance / Self.bottomEaseRamp, 1)
        let topAlpha = 1 - (1 - Self.topMinAlpha) * topProgress
        let bottomAlpha = 1 - (1 - Self.bottomMinAlpha) * bottomProgress

        // Keep top/bottom bands strictly non-overlapping even when an expanded header is tall.
        let topClearEdge = min(0.75, topInset / height)
        let topEnd = min(0.85, topFade / height)
        let bottomEnd = max(topEnd, 1 - bottomFade / height)
        let bottomMid = min(1, bottomEnd + (1 - bottomEnd) / 2)

        return [
            .init(color: .black.opacity(0), location: 0),
            .init(color: .black.opacity(topAlpha), location: max(0, min(topClearEdge, topEnd))),
            .init(color: .black, location: topEnd),
            .init(color: .black, location: bottomEnd),
            .init(color: .black.opacity(bottomAlpha), location: bottomMid),
            .init(color: .black.opacity(0), location: 1)
        ]
    }
}

extension View {
    /// Attach to a `ScrollView` before `thinScrollbar()` so the scrollbar overlay stays unmasked.
    func edgeDissolve(
        topInset: CGFloat = Theme.Size.compactHeight,
        bottomInset: CGFloat = Theme.Size.bottomBarHeight
    ) -> some View {
        modifier(EdgeDissolveMask(topInset: topInset, bottomInset: bottomInset))
    }
}
