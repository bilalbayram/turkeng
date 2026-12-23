import AppKit
import SwiftUI

/// Thin auto-hiding SwiftUI overlay scrollbar with AppKit pointer tracking and drag handling.
struct ThinScrollbar: ViewModifier {
    private struct Metrics: Equatable {
        var offset: CGFloat = 0
        var insetTop: CGFloat = 0
        var insetBottom: CGFloat = 0
        var content: CGFloat = 0
        var viewport: CGFloat = 0
        var visibleHeight: CGFloat { max(0, viewport - insetTop - insetBottom) }
        var scrollable: Bool { content > visibleHeight + 1 }
    }

    @State private var isScrolling = false
    @State private var isHoveringTrack = false
    @State private var isDragging = false
    @State private var metrics = Metrics()
    @State private var inZone = false
    @State private var scrollStop: Task<Void, Never>?
    @State private var hoverExit: Task<Void, Never>?

    private let thinWidth: CGFloat = 6
    private let expandedWidth: CGFloat = 10
    private let inset: CGFloat = 3
    private let minThumb: CGFloat = 28
    private let hoverZone: CGFloat = 16

    private let fadeCurve: Animation = .easeOut(duration: 0.18)
    private let morphCurve: Animation = .spring(response: 0.28, dampingFraction: 0.85)

    private var visible: Bool { isScrolling || isHoveringTrack || isDragging }
    private var expanded: Bool { isHoveringTrack || isDragging }

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Metrics.self) { geo in
                Metrics(
                    offset: geo.contentOffset.y,
                    insetTop: geo.contentInsets.top,
                    insetBottom: geo.contentInsets.bottom,
                    content: geo.contentSize.height,
                    viewport: geo.containerSize.height
                )
            } action: { _, new in
                metrics = new
            }
            .onScrollPhaseChange { _, phase in
                guard !isDragging else { return }
                phase == .idle ? scheduleScrollStop() : beganScrolling()
            }
            .overlay(alignment: .topTrailing) { bar }
            .overlay {
                ScrollbarInteraction(
                    edgeWidth: hoverZone,
                    inset: inset,
                    thumbY: thumbOffset,
                    thumbHeight: thumbHeight,
                    thumbGrabbable: metrics.scrollable && visible,
                    railActive: metrics.scrollable && expanded,
                    onZoneChange: updateZone,
                    onDragChange: dragChanged
                )
            }
    }

    @ViewBuilder
    private var bar: some View {
        if metrics.scrollable {
            ZStack(alignment: .top) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: expandedWidth, height: track)
                    .offset(y: inset)
                    .opacity(expanded ? 1 : 0)

                Capsule()
                    .fill(Color.primary.opacity(isDragging ? 0.50 : (expanded ? 0.42 : 0.30)))
                    .frame(width: expanded ? expandedWidth : thinWidth, height: thumbHeight)
                    .frame(width: expandedWidth)
                    .offset(y: thumbOffset)
                    .opacity(visible ? 1 : 0)
            }
            .frame(width: expandedWidth)
            .padding(.trailing, inset)
            .allowsHitTesting(false)
        }
    }

    private var track: CGFloat { max(0, metrics.viewport - inset * 2) }

    private var thumbHeight: CGFloat {
        guard metrics.content > 0 else { return minThumb }
        return min(track, max(minThumb, track * metrics.visibleHeight / metrics.content))
    }

    private var thumbOffset: CGFloat {
        let maxScroll = max(0, metrics.content - metrics.visibleHeight)
        guard maxScroll > 0 else { return inset }
        let fraction = min(1, max(0, (metrics.offset + metrics.insetTop) / maxScroll))
        return inset + fraction * (track - thumbHeight)
    }

    private func beganScrolling() {
        scrollStop?.cancel()
        withAnimation(fadeCurve) { isScrolling = true }
    }

    private func scheduleScrollStop() {
        scrollStop?.cancel()
        scrollStop = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            withAnimation(fadeCurve) { isScrolling = false }
        }
    }

    private func dragChanged(_ dragging: Bool) {
        withAnimation(morphCurve) { isDragging = dragging }
        if dragging {
            scrollStop?.cancel()
        } else {
            isScrolling = true
            scheduleScrollStop()
        }
    }

    private func updateZone(_ nowInZone: Bool) {
        guard nowInZone != inZone else { return }
        inZone = nowInZone
        if nowInZone {
            hoverExit?.cancel()
            withAnimation(morphCurve) { isHoveringTrack = true }
        } else {
            scheduleHoverExit()
        }
    }

    private func scheduleHoverExit() {
        hoverExit?.cancel()
        hoverExit = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation(morphCurve) { isHoveringTrack = false }
        }
    }
}

extension View {
    func thinScrollbar() -> some View {
        modifier(ThinScrollbar())
    }

    func hideNativeScrollers() -> some View {
        background(NativeScrollerHider().frame(width: 0, height: 0))
    }
}

private struct NativeScrollerHider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HiderView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? HiderView)?.applyOverlayStyle()
    }

    private final class HiderView: NSView {
        private var retriesLeft = 10
        private var styleObserver: NSObjectProtocol?

        override init(frame: NSRect) { super.init(frame: frame) }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        deinit {
            if let styleObserver {
                NotificationCenter.default.removeObserver(styleObserver)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                if let styleObserver {
                    NotificationCenter.default.removeObserver(styleObserver)
                    self.styleObserver = nil
                }
                return
            }
            if styleObserver == nil {
                styleObserver = NotificationCenter.default.addObserver(
                    forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    DispatchQueue.main.async { self?.applyOverlayStyle() }
                }
            }
            retriesLeft = 10
            applyOverlayStyle()
        }

        func applyOverlayStyle() {
            guard let scrollView = enclosingScrollView else {
                guard retriesLeft > 0 else { return }
                retriesLeft -= 1
                DispatchQueue.main.async { [weak self] in self?.applyOverlayStyle() }
                return
            }
            guard scrollView.scrollerStyle != .overlay
                || scrollView.hasVerticalScroller
                || scrollView.hasHorizontalScroller
            else { return }
            scrollView.scrollerStyle = .overlay
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.tile()
        }
    }
}

private struct ScrollbarInteraction: NSViewRepresentable {
    let edgeWidth: CGFloat
    let inset: CGFloat
    let thumbY: CGFloat
    let thumbHeight: CGFloat
    let thumbGrabbable: Bool
    let railActive: Bool
    let onZoneChange: @MainActor (Bool) -> Void
    let onDragChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        InteractionView(onZoneChange: onZoneChange, onDragChange: onDragChange)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? InteractionView else { return }
        view.edgeWidth = edgeWidth
        view.inset = inset
        view.thumbY = thumbY
        view.thumbHeight = thumbHeight
        view.thumbGrabbable = thumbGrabbable
        view.railActive = railActive
        view.onZoneChange = onZoneChange
        view.onDragChange = onDragChange
    }

    private final class InteractionView: NSView {
        var edgeWidth: CGFloat = 0
        var inset: CGFloat = 0
        var thumbY: CGFloat = 0
        var thumbHeight: CGFloat = 0
        var thumbGrabbable = false
        var railActive = false
        var onZoneChange: @MainActor (Bool) -> Void
        var onDragChange: @MainActor (Bool) -> Void

        private var lastInZone = false
        private var dragStart: (pointerY: CGFloat, offset: CGFloat)?
        private weak var scrollView: NSScrollView?

        init(
            onZoneChange: @escaping @MainActor (Bool) -> Void,
            onDragChange: @escaping @MainActor (Bool) -> Void
        ) {
            self.onZoneChange = onZoneChange
            self.onDragChange = onDragChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let superview else { return nil }
            let p = convert(point, from: superview)
            if grabRect.contains(p) { return self }
            if railActive && p.x >= bounds.width - edgeWidth { return self }
            return nil
        }

        private var grabRect: CGRect {
            guard thumbGrabbable else { return .null }
            return CGRect(x: bounds.width - edgeWidth, y: thumbY, width: edgeWidth, height: thumbHeight)
        }

        override func scrollWheel(with event: NSEvent) {
            if let target = targetScrollView() {
                target.scrollWheel(with: event)
            } else {
                super.scrollWheel(with: event)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard let target = targetScrollView() else { return }
            let p = convert(event.locationInWindow, from: nil)
            if !(thumbY...(thumbY + thumbHeight)).contains(p.y) {
                jumpThumb(toPointerY: p.y, in: target)
            }
            dragStart = (p.y, target.contentView.bounds.origin.y)
            onDragChange(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let dragStart, let target = targetScrollView() else { return }
            let (minOffset, maxOffset) = offsetRange(of: target.contentView)
            let travel = trackTravel
            guard maxOffset > minOffset, travel > 0 else { return }
            let p = convert(event.locationInWindow, from: nil)
            let offset = dragStart.offset + (p.y - dragStart.pointerY) / travel * (maxOffset - minOffset)
            scroll(target, toOffset: min(maxOffset, max(minOffset, offset)))
        }

        override func mouseUp(with event: NSEvent) {
            guard dragStart != nil else { return }
            dragStart = nil
            onDragChange(false)
        }

        private var trackTravel: CGFloat { (bounds.height - inset * 2) - thumbHeight }

        private func jumpThumb(toPointerY y: CGFloat, in target: NSScrollView) {
            let (minOffset, maxOffset) = offsetRange(of: target.contentView)
            let travel = trackTravel
            guard maxOffset > minOffset, travel > 0 else { return }
            let thumbTop = min(inset + travel, max(inset, y - thumbHeight / 2))
            let fraction = (thumbTop - inset) / travel
            scroll(target, toOffset: minOffset + fraction * (maxOffset - minOffset))
        }

        private func offsetRange(of clip: NSClipView) -> (min: CGFloat, max: CGFloat) {
            var probe = clip.bounds
            probe.origin.y = -1_000_000_000
            let minY = clip.constrainBoundsRect(probe).origin.y
            probe.origin.y = 1_000_000_000
            let maxY = clip.constrainBoundsRect(probe).origin.y
            return (minY, maxY)
        }

        private func scroll(_ target: NSScrollView, toOffset y: CGFloat) {
            let clip = target.contentView
            var origin = clip.bounds.origin
            origin.y = y
            clip.scroll(to: origin)
            target.reflectScrolledClipView(clip)
        }

        private func targetScrollView() -> NSScrollView? {
            if let scrollView, scrollView.window === window { return scrollView }
            var branch: NSView = self
            var node = superview
            while let ancestor = node {
                if let found = Self.firstScrollView(under: ancestor, excluding: branch) {
                    scrollView = found
                    return found
                }
                branch = ancestor
                node = ancestor.superview
            }
            return nil
        }

        private static func firstScrollView(under view: NSView, excluding: NSView?) -> NSScrollView? {
            for sub in view.subviews where sub !== excluding {
                if let scroll = sub as? NSScrollView { return scroll }
                if let scroll = firstScrollView(under: sub, excluding: nil) { return scroll }
            }
            return nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero,
                    options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                    owner: self
                )
            )
        }

        override func mouseMoved(with event: NSEvent) { report(event) }
        override func mouseEntered(with event: NSEvent) { report(event) }
        override func mouseExited(with event: NSEvent) { update(inZone: false) }

        private func report(_ event: NSEvent) {
            let x = convert(event.locationInWindow, from: nil).x
            update(inZone: x >= bounds.width - edgeWidth)
        }

        private func update(inZone: Bool) {
            guard inZone != lastInZone else { return }
            lastInZone = inZone
            onZoneChange(inZone)
        }
    }
}
