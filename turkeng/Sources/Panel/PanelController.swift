import AppKit
import QuartzCore
import SwiftUI

final class PanelController {
    private let panelWidth: CGFloat = Theme.Size.panelWidth
    private let minimumPanelHeight: CGFloat = Theme.Size.compactHeight

    private var panel: FloatingPanel?
    private let service: TranslationService
    private var clickMonitor: Any?
    private var sizeObservation: NSKeyValueObservation?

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

    private func presentPanel() {
        let panel = ensurePanel()
        guard let screen = NSScreen.main else { return }

        // Flush first-mount layout off-screen before sizing so the panel opens cleanly.
        panel.contentView?.layoutSubtreeIfNeeded()
        let contentSize = panel.contentView?.fittingSize ?? NSSize(width: panelWidth, height: minimumPanelHeight)
        let panelHeight = max(contentSize.height, minimumPanelHeight)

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
        NSApp.activate(ignoringOtherApps: true)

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
        panel?.orderOut(nil)
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    private func ensurePanel() -> FloatingPanel {
        if let panel { return panel }

        let panelView = TranslationPanelView(service: service)
        let hostingView = NSHostingView(rootView: panelView)

        let rect = NSRect(x: 0, y: 0, width: panelWidth, height: minimumPanelHeight)
        let newPanel = FloatingPanel(contentRect: rect, content: hostingView)
        newPanel.onAcceptGhostText = { [weak self] in
            self?.service.acceptGhostText() ?? false
        }

        // KVO-observe intrinsic size changes to dynamically resize the panel
        sizeObservation = hostingView.observe(\.intrinsicContentSize, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.adjustPanelSize()
            }
        }

        self.panel = newPanel
        return newPanel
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

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(newFrame, display: true)
        } completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.invalidateShadow()
            }
        }
    }
}
