import AppKit

final class FloatingPanel: NSPanel {

    /// Returns `true` when ghost text was accepted, `false` if nothing to accept.
    var onAcceptGhostText: (() -> Bool)?
    /// Routes Escape and cancel operations through the panel controller.
    var onDismiss: (() -> Void)?
    /// Opens Settings through SwiftUI's `openSettings` environment action.
    var onOpenSettings: (() -> Void)?

    private static let caretColor = NSColor(Theme.Colors.textPrimary)
    private static let activeModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    init(contentRect: NSRect, content: NSView) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        allowsToolTipsWhenApplicationIsInactive = true
        acceptsMouseMovedEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.modalPanel.rawValue + 1)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = false
        animationBehavior = .documentWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false

        // Host SwiftUI directly without a CALayer mask; SwiftUI's root clipShape
        // owns the continuous corner silhouette and drives the native window shadow.
        content.wantsLayer = true
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    // Keep Liquid Glass rendered in its active appearance.
    override var canBecomeMain: Bool { true }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard super.makeFirstResponder(responder) else { return false }
        (firstResponder as? NSTextView)?.insertionPointColor = Self.caretColor
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if let onDismiss {
            onDismiss()
        } else {
            orderOut(nil)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection(Self.activeModifiers)

            // ⌘, — open Settings
            if modifiers == .command, event.charactersIgnoringModifiers == "," {
                if let onOpenSettings {
                    onOpenSettings()
                    return
                }
                if NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
                    return
                }
            }

            // Unmodified TAB — accept ghost text if available
            if modifiers.isEmpty, event.keyCode == 48 {
                if onAcceptGhostText?() == true { return }
            }

            // Unmodified Right arrow — accept ghost text only with an empty selection at UTF-16 end
            if modifiers.isEmpty, event.keyCode == 124 {
                if let editor = firstResponder as? NSTextView,
                   editor.selectedRange.length == 0,
                   editor.selectedRange.location == editor.string.utf16.count,
                   onAcceptGhostText?() == true {
                    return
                }
            }
        }
        super.sendEvent(event)
    }

    // resignKey intentionally NOT overridden — the Translation framework's
    // ViewBridge remote service can momentarily steal key status, which would
    // dismiss the panel mid-translation. Click-outside is handled by a global
    // event monitor in PanelController instead.
}
