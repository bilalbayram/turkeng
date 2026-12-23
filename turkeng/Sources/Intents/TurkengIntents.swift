import AppIntents
import Foundation

/// Single MainActor bridge between App Intents and the app's floating panel & lifecycle.
@MainActor
final class TurkengIntentRouter {
    static let shared = TurkengIntentRouter()

    private var openPanelHandler: ((String?) -> Void)?
    private var inlineIntentStateHandler: ((Int) -> Void)?
    private var pendingOpenText: String??
    private(set) var activeInlineIntentCount = 0
    private(set) var hasHandledInlineIntent = false

    /// Duplicate instances must defer termination while any inline intent is still running.
    var canTerminateDuplicateProcess: Bool {
        activeInlineIntentCount == 0
    }

    init() {}

    func registerOpenPanelHandler(_ handler: @escaping (String?) -> Void) {
        openPanelHandler = handler
        if let pending = pendingOpenText {
            pendingOpenText = nil
            handler(pending)
        }
    }

    func registerInlineIntentStateHandler(_ handler: @escaping (Int) -> Void) {
        inlineIntentStateHandler = handler
        if activeInlineIntentCount > 0 || hasHandledInlineIntent {
            handler(activeInlineIntentCount)
        }
    }

    func beginInlineIntent() {
        hasHandledInlineIntent = true
        activeInlineIntentCount += 1
        inlineIntentStateHandler?(activeInlineIntentCount)
    }

    func endInlineIntent() {
        activeInlineIntentCount = max(0, activeInlineIntentCount - 1)
        inlineIntentStateHandler?(activeInlineIntentCount)
    }

    func openPanel(with text: String?) {
        if let openPanelHandler {
            openPanelHandler(text)
        } else {
            pendingOpenText = .some(text)
        }
    }
}

enum TranslationDirectionOption: String, AppEnum {
    case auto
    case turkishToEnglish
    case englishToTurkish

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Translation Direction"

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .auto: "Auto-detect",
        .turkishToEnglish: "Turkish → English",
        .englishToTurkish: "English → Turkish"
    ]

    var forcedDirection: TranslationDirection? {
        switch self {
        case .auto:
            nil
        case .turkishToEnglish:
            .turkishToEnglish
        case .englishToTurkish:
            .englishToTurkish
        }
    }
}

enum TurkengIntentError: Error, CustomLocalizedStringResourceConvertible {
    case emptyInput
    case translationFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .emptyInput:
            "Provide text to translate."
        case .translationFailed(let message):
            LocalizedStringResource(stringLiteral: message)
        }
    }
}

/// Inline Siri, Spotlight, and Shortcuts action that translates text without opening the app.
struct TranslateTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Translate Text"
    static let description = IntentDescription(
        "Translates text between Turkish and English using your configured backend in turkeng Settings. If a network backend (MyMemory or Google Translate) is selected, submitted text is sent to that provider."
    )
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Text", requestValueDialog: "What would you like to translate?")
    var text: String

    @Parameter(title: "Direction", default: .auto)
    var direction: TranslationDirectionOption

    @Parameter(title: "Copy to Clipboard", default: false)
    var copyToClipboard: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Translate \(\.$text)") {
            \.$direction
            \.$copyToClipboard
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        TurkengIntentRouter.shared.beginInlineIntent()
        defer { TurkengIntentRouter.shared.endInlineIntent() }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TurkengIntentError.emptyInput
        }

        let settings = AppSettings.shared
        let clipboardWriter: any TranslationClipboardWriting = copyToClipboard
            ? PasteboardTranslationClipboardWriter()
            : NoopTranslationClipboardWriter()

        let service = TranslationService(
            settingsProvider: { settings.translationSettings },
            clipboardWriter: clipboardWriter
        )

        await service.translateNow(
            trimmed,
            forcedDirection: direction.forcedDirection,
            headless: true
        )
        try Task.checkCancellation()

        guard let translated = service.matches.first?.translation, !translated.isEmpty else {
            let reason = service.statusMessage ?? "Could not translate the provided text."
            throw TurkengIntentError.translationFailed(reason)
        }

        if copyToClipboard {
            try Task.checkCancellation()
            _ = service.copySelected()
        }

        return .result(
            value: translated,
            dialog: IntentDialog("\(translated)")
        )
    }
}

/// Opens the floating Liquid Glass translation panel, optionally pre-filled with text.
struct OpenTranslatorIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Translator"
    static let description = IntentDescription(
        "Opens the turkeng translation panel, optionally pre-filled with text to translate."
    )
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Text")
    var text: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Open turkeng") {
            \.$text
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        TurkengIntentRouter.shared.openPanel(with: trimmed?.isEmpty == true ? nil : trimmed)
        return .result()
    }
}

struct TurkengShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .blue }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TranslateTextIntent(),
            phrases: [
                "Translate with \(.applicationName)",
                "Translate text in \(.applicationName)",
                "Translate Turkish with \(.applicationName)",
                "Translate English with \(.applicationName)"
            ],
            shortTitle: "Translate Text",
            systemImageName: "translate"
        )

        AppShortcut(
            intent: OpenTranslatorIntent(),
            phrases: [
                "Open \(.applicationName)",
                "Quick translate with \(.applicationName)"
            ],
            shortTitle: "Open Translator",
            systemImageName: "character.book.closed"
        )
    }
}
