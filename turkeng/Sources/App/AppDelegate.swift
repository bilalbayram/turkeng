import AppKit
import HotKey

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings: AppSettings
    private let panelController: PanelController
    private let handoffStore: ExternalHandoffStore
    let updateChecker: UpdateChecker
    private var hotKey: HotKey?
    private var runningPeer: NSRunningApplication?
    private var duplicateLaunchRelayWorkItem: DispatchWorkItem?
    private var handledExternalLaunchRequest = false
    private var pendingDuplicateTermination = false

    private static let showPanelNotificationName = "com.bilalbayram.turkeng.showPanel"
    private static let showPanelWithHandoffNotificationName = "com.bilalbayram.turkeng.showPanelWithHandoff"

    override init() {
        let settings = AppSettings.shared
        self.settings = settings
        self.panelController = PanelController(settings: settings)
        self.handoffStore = ExternalHandoffStore()
        self.updateChecker = UpdateChecker()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        runningPeer = findRunningPeer()
        handoffStore.cleanupExpired()

        NSApp.setActivationPolicy(.accessory)

        registerHotKey()
        registerServicesProvider()
        registerIntentRouter()
        observeHotkeySettings()
        observeTranslationSettings()
        // Only the primary instance observes handoff notifications so a duplicate sender
        // can never race and consume its own handoff payload.
        if runningPeer == nil {
            listenForPanelNotifications()
        }
        scheduleDuplicateLaunchRelayIfNeeded()

        Task { await updateChecker.checkOnLaunchIfNeeded() }
    }

    private func registerIntentRouter() {
        TurkengIntentRouter.shared.registerOpenPanelHandler { [weak self] text in
            self?.handleExternalOpenRequest(text: text)
        }
        TurkengIntentRouter.shared.registerInlineIntentStateHandler { [weak self] activeCount in
            guard let self else { return }
            self.handledExternalLaunchRequest = true
            self.duplicateLaunchRelayWorkItem?.cancel()
            self.duplicateLaunchRelayWorkItem = nil
            if self.runningPeer != nil {
                self.pendingDuplicateTermination = true
                if activeCount == 0 {
                    self.requestDuplicateTerminationIfIdle(delay: 0.5)
                }
            }
        }
    }

    private func requestDuplicateTerminationIfIdle(delay: TimeInterval = 0) {
        guard pendingDuplicateTermination,
              runningPeer != nil,
              TurkengIntentRouter.shared.canTerminateDuplicateProcess
        else {
            return
        }

        let terminate: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self,
                  self.pendingDuplicateTermination,
                  self.runningPeer != nil,
                  TurkengIntentRouter.shared.canTerminateDuplicateProcess
            else {
                return
            }
            NSApp.terminate(nil)
        }

        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: terminate)
        } else {
            DispatchQueue.main.async(execute: terminate)
        }
    }

    /// Centralized entry point for Services and App Intents. Cancels the generic
    /// duplicate-launch relay and forwards payloads safely via the sandbox container.
    func handleExternalOpenRequest(text: String?) {
        handledExternalLaunchRequest = true
        duplicateLaunchRelayWorkItem?.cancel()
        duplicateLaunchRelayWorkItem = nil

        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = (trimmed?.isEmpty == false) ? trimmed : nil

        if let runningPeer {
            forwardToRunningPeer(runningPeer, text: payload)
            return
        }

        if let payload {
            panelController.show(with: payload)
        } else {
            panelController.show()
        }
    }

    /// Called when the user re-opens the app (e.g. from Dock or Finder)
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !panelController.isVisible else { return false }
        panelController.show()
        return false
    }

    // MARK: - Single Instance

    private func findRunningPeer() -> NSRunningApplication? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        let others = running.filter { $0 != NSRunningApplication.current }
        return others.first
    }

    private func listenForPanelNotifications() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(
            self,
            selector: #selector(handleShowPanelNotification),
            name: .init(Self.showPanelNotificationName),
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleShowPanelWithHandoffNotification),
            name: .init(Self.showPanelWithHandoffNotificationName),
            object: nil
        )
    }

    @objc private func handleShowPanelNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.runningPeer == nil else { return }
            self.panelController.show()
        }
    }

    @objc private func handleShowPanelWithHandoffNotification(_ notification: Notification) {
        let token = notification.object as? String
        DispatchQueue.main.async { [weak self] in
            guard let self, self.runningPeer == nil else { return }
            if let text = self.handoffStore.consume(token: token), !text.isEmpty {
                self.panelController.show(with: text)
            } else {
                self.panelController.show()
            }
        }
    }

    func togglePanel() {
        panelController.toggle()
    }

    func checkForUpdates() async {
        await updateChecker.checkForUpdates()
    }

    @objc func translateSelection(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let selectedText =
            pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let selectedText, !selectedText.isEmpty else {
            error.pointee = "No text selection was provided." as NSString
            return
        }

        handleExternalOpenRequest(text: selectedText)
    }

    // MARK: - Hotkey

    private func registerHotKey() {
        hotKey = nil // unregister previous

        hotKey = HotKey(
            key: settings.hotkeyLetter.hotKey,
            modifiers: settings.hotkeyModifier.eventFlags
        )
        hotKey?.keyDownHandler = { [weak self] in
            self?.panelController.toggle()
        }
    }

    private func registerServicesProvider() {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    private func scheduleDuplicateLaunchRelayIfNeeded() {
        guard let runningPeer else { return }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.handledExternalLaunchRequest else { return }
            self.forwardToRunningPeer(runningPeer, text: nil)
        }
        duplicateLaunchRelayWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    private func forwardToRunningPeer(_ peer: NSRunningApplication, text: String?) {
        let center = DistributedNotificationCenter.default()
        if let text, !text.isEmpty, let token = handoffStore.write(text: text) {
            // Payload-free distributed notification (App Sandbox strips userInfo);
            // the token points to the one-time handoff file in the shared container.
            center.postNotificationName(
                .init(Self.showPanelWithHandoffNotificationName),
                object: token,
                userInfo: nil,
                deliverImmediately: true
            )
        } else {
            center.postNotificationName(
                .init(Self.showPanelNotificationName),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
        }
        peer.activate()
        pendingDuplicateTermination = true
        requestDuplicateTerminationIfIdle()
    }

    private func observeHotkeySettings() {
        withObservationTracking {
            _ = settings.hotkeyModifier
            _ = settings.hotkeyLetter
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.registerHotKey()
                self?.observeHotkeySettings()
            }
        }
    }

    private func observeTranslationSettings() {
        withObservationTracking {
            _ = settings.translationMode
            _ = settings.googleAPIKey
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.panelController.handleTranslationSettingsChanged()
                self?.observeTranslationSettings()
            }
        }
    }
}

private extension HotkeyLetter {
    var hotKey: Key {
        switch self {
        case .a: .a
        case .b: .b
        case .c: .c
        case .d: .d
        case .e: .e
        case .f: .f
        case .g: .g
        case .h: .h
        case .i: .i
        case .j: .j
        case .k: .k
        case .l: .l
        case .m: .m
        case .n: .n
        case .o: .o
        case .p: .p
        case .q: .q
        case .r: .r
        case .s: .s
        case .t: .t
        case .u: .u
        case .v: .v
        case .w: .w
        case .x: .x
        case .y: .y
        case .z: .z
        }
    }
}

private extension HotkeyModifier {
    var eventFlags: NSEvent.ModifierFlags {
        switch self {
        case .option:
            .option
        case .command:
            .command
        case .control:
            .control
        case .shift:
            .shift
        }
    }
}
