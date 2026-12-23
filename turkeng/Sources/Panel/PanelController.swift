import AppKit
import SwiftUI

@Observable
final class PanelPresentationState {
    var focusToken = UUID()
    var openSettingsToken = UUID()
}

final class PanelController {
    private let panelWidth: CGFloat = Theme.Size.panelWidth
    private let minimumPanelHeight: CGFloat = Theme.Size.compactHeight

    private var panel: FloatingPanel?
    private let service: TranslationService
    private let presentationState = PanelPresentationState()
    private var clickMonitor: Any?
    private var sizeObservation: NSKeyValueObservation?
    private var pendingResizeScheduled = false

    var isVisible: Bool {
        panel?.isVisible == true
    }

    init(settings: AppSettings) {
        self.service = TranslationService(
            settingsProvider: { settings.translationSettings },
            clipboardWriter: PasteboardTranslationClipboardWriter()
        )
    }

    func toggle() {
        if let panel, panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        service.reset()
        presentPanel()
    }

    func show(with text: String) {
        service.reset()
        service.replaceInput(with: text)
        presentPanel()
    }

    func handleTranslationSettingsChanged() {
        service.handleSettingsChanged(isPanelVisible: isVisible)
    }

    private func presentPanel() {
        let panel = ensurePanel()
        service.prewarmIfNeeded()
        presentationState.focusToken = UUID()
        guard let screen = NSScreen.main else { return }

        // Flush layout off-screen before sizing so prefilled/multiline opens at the right height.
        panel.contentView?.layoutSubtreeIfNeeded()
        let contentSize = panel.contentView?.fittingSize ?? NSSize(width: panelWidth, height: minimumPanelHeight)
        let maxHeight: CGFloat = screen.visibleFrame.height * 0.78
        let panelHeight = min(max(contentSize.height, minimumPanelHeight), maxHeight).rounded()

        // Center horizontally; anchor top edge 18% below the visible screen top so it grows downward.
        let screenFrame = screen.visibleFrame
        let panelOriginX = (screenFrame.midX - panelWidth / 2).rounded()
        let topEdge = (screenFrame.maxY - screenFrame.height * Theme.Size.paletteTopMarginFraction).rounded()
        let panelOriginY = topEdge - panelHeight
        panel.setFrame(
            NSRect(x: panelOriginX, y: panelOriginY, width: panelWidth, height: panelHeight),
            display: true
        )
        panel.invalidateShadow()

        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak panel] in
            guard let panel, panel.isVisible, !panel.isKeyWindow else { return }
            panel.makeKeyAndOrderFront(nil)
        }

        self.panel = panel

        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
        }
        // Global monitor fires on mouse clicks outside our app's windows
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }
    }

    func hide() {
        pendingResizeScheduled = false
        service.cancelPendingWork()
        panel?.orderOut(nil)
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    private func ensurePanel() -> FloatingPanel {
        if let panel { return panel }

        let panelView = TranslationPanelView(service: service, presentationState: presentationState)
        let hostingView = NSHostingView(rootView: panelView)

        let rect = NSRect(x: 0, y: 0, width: panelWidth, height: minimumPanelHeight)
        let newPanel = FloatingPanel(contentRect: rect, content: hostingView)
        newPanel.onAcceptGhostText = { [weak self] in
            self?.service.acceptGhostText() ?? false
        }
        newPanel.onDismiss = { [weak self] in
            self?.hide()
        }
        newPanel.onOpenSettings = { [weak self] in
            self?.presentationState.openSettingsToken = UUID()
        }

        // Coalesce KVO intrinsic size bursts to at most one frame adjustment per runloop turn.
        sizeObservation = hostingView.observe(\.intrinsicContentSize, options: [.new]) { [weak self] _, _ in
            self?.schedulePanelResize()
        }

        self.panel = newPanel
        return newPanel
    }

    private func schedulePanelResize() {
        guard !pendingResizeScheduled else { return }
        pendingResizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingResizeScheduled = false
            self.adjustPanelSize()
        }
    }

    private func adjustPanelSize() {
        guard let panel, panel.isVisible else { return }
        guard let contentView = panel.contentView else { return }

        let fittingSize = contentView.fittingSize
        let maxHeight: CGFloat = (NSScreen.main?.visibleFrame.height ?? 800) * 0.78
        let newHeight = min(max(fittingSize.height, minimumPanelHeight), maxHeight).rounded()

        let oldFrame = panel.frame
        guard abs(newHeight - oldFrame.height) > 0.5 else { return }

        // Pin top edge: in AppKit y=0 is bottom, so adjust origin.y
        let topEdge = oldFrame.origin.y + oldFrame.size.height
        let newY = topEdge - newHeight
        let newFrame = NSRect(x: oldFrame.origin.x, y: newY, width: panelWidth, height: newHeight)

        // Resize instantaneously without animating Liquid Glass across intermediate frames.
        panel.setFrame(newFrame, display: true)
        panel.invalidateShadow()
    }
}
