import Foundation
import NaturalLanguage
import OSLog
import Translation

enum TranslationMatchSource: Equatable, Sendable {
    case appleTranslation
    case appleIntelligence
    case myMemory
    case google
    case other
}

struct TranslationMatch: Identifiable, Equatable {
    let id: String
    let translation: String
    let matchScore: Double // 0.0–1.0
    let contextHint: String? // "Noun", "Verb", "Formal", "Idiom", etc.
    let isPrimary: Bool // true = Apple Translation primary result
    let source: TranslationMatchSource

    init(
        id: String,
        translation: String,
        matchScore: Double,
        contextHint: String?,
        isPrimary: Bool,
        source: TranslationMatchSource = .other
    ) {
        self.id = id
        self.translation = translation
        self.matchScore = matchScore
        self.contextHint = contextHint
        self.isPrimary = isPrimary
        self.source = source
    }
}

@Observable
final class TranslationService {
    private struct AppleTranslationRequest {
        let generation: UInt64
        let text: String
        let direction: TranslationDirection
        let configuration: TranslationSession.Configuration
    }

    var inputText: String = ""
    var translatedText: String = ""
    var isTranslating: Bool = false
    var matches: [TranslationMatch] = []
    var selectedIndex: Int = 0
    private(set) var selectedMatchID: String?
    var currentDirection: TranslationDirection?
    var isDirectionReversed = false
    private(set) var statusMessage: String?

    static var supportsDirectAppleTranslation: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    var appleTranslationConfiguration: TranslationSession.Configuration? {
        appleTranslationRequest?.configuration
    }

    var queryHistory: [String] {
        autocomplete.queryHistory
    }

    private var debounceTask: Task<Void, Never>?
    private var appleTranslationTask: Task<Void, Never>?
    private var serviceBackendTasks: [Task<Void, Never>] = []
    private var appleResult: TranslationMatch?
    private var appleTranslationRequest: AppleTranslationRequest?
    private var appleTranslationInFlight = false
    private var appleFailureMessage: String?
    private var serviceBackendResults: [TranslationServiceProvider: [TranslationMatch]] = [:]
    private var serviceBackendFailures: [TranslationServiceProvider: TranslationBackendError] = [:]
    private var activeServiceProviders: [TranslationServiceProvider] = []
    private var installedDirections: Set<String> = []
    /// Retained per language pair so consecutive macOS 15 `.translationTask` replacements
    /// advance `.version` on invalidate() instead of comparing equal.
    private var lastAppleConfigurations: [String: TranslationSession.Configuration] = [:]
    private var requestGeneration: UInt64 = 0
    private var hasExplicitSelection = false
    private var lastScheduledInput: String?
    private var autocomplete = TranslationAutocomplete()
    private let debounceDuration: Duration
    private let directAppleTranslationSupported: Bool
    private let settingsProvider: () -> TranslationRuntimeSettings
    private let backendProvider: (TranslationRuntimeSettings) -> [any TranslationBackend]
    private let clipboardWriter: any TranslationClipboardWriting
    private let languageAvailabilityProvider: () -> LanguageAvailability
    private let logger: Logger

    init(
        debounceDuration: Duration = .milliseconds(300),
        directAppleTranslationSupported: Bool = TranslationService.supportsDirectAppleTranslation,
        settingsProvider: @escaping () -> TranslationRuntimeSettings,
        backendProvider: @escaping (TranslationRuntimeSettings) -> [any TranslationBackend] =
            TranslationService.liveBackends,
        clipboardWriter: any TranslationClipboardWriting = NoopTranslationClipboardWriter(),
        languageAvailabilityProvider: @escaping () -> LanguageAvailability = { LanguageAvailability() },
        logger: Logger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "com.bilalbayram.turkeng",
            category: "TranslationService"
        )
    ) {
        self.debounceDuration = debounceDuration
        self.directAppleTranslationSupported = directAppleTranslationSupported
        self.settingsProvider = settingsProvider
        self.backendProvider = backendProvider
        self.clipboardWriter = clipboardWriter
        self.languageAvailabilityProvider = languageAvailabilityProvider
        self.logger = logger
    }
}

extension TranslationService {
    func prewarmIfNeeded() {
        let settings = settingsProvider()
        if settings.serviceProvider == .appleIntelligence {
            AppleIntelligenceBackend.prewarmIfAvailable()
        }
    }

    func replaceInput(with text: String) {
        inputText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        onInputChanged()
    }

    /// Called by the SwiftUI editor's `onChange(of: inputText)`. Skips duplicate scheduling
    /// when `replaceInput` or `acceptGhostText` already scheduled the exact same input.
    func onUserInputEdited() {
        if let lastScheduledInput, lastScheduledInput == inputText {
            self.lastScheduledInput = nil
            return
        }
        onInputChanged()
    }

    func onInputChanged() {
        lastScheduledInput = inputText
        debounceTask?.cancel()
        cancelActiveTranslation()
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            resetVisibleResults()
            currentDirection = nil
            isDirectionReversed = false
            return
        }

        currentDirection = previewDirection(for: trimmed)
        beginTranslation()

        debounceTask = Task { @MainActor in
            try? await Task.sleep(for: debounceDuration)
            guard !Task.isCancelled else { return }

            await translateNow(trimmed)
        }
    }

    func cancelPendingWork() {
        debounceTask?.cancel()
        debounceTask = nil
        cancelActiveTranslation()
        isTranslating = false
    }

    func handleSettingsChanged(isPanelVisible: Bool) {
        debounceTask?.cancel()
        debounceTask = nil
        cancelActiveTranslation()

        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isPanelVisible, !trimmed.isEmpty else {
            resetVisibleResults()
            return
        }

        currentDirection = previewDirection(for: trimmed)
        beginTranslation()
        debounceTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await translateNow(trimmed)
        }
    }

    func reset() {
        lastScheduledInput = nil
        debounceTask?.cancel()
        debounceTask = nil
        cancelActiveTranslation()
        inputText = ""
        resetVisibleResults()
        currentDirection = nil
        isDirectionReversed = false
    }

    func detectDirectionUsingNaturalLanguage(for text: String) -> TranslationDirection {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let detected = recognizer.dominantLanguage

        if detected == .turkish {
            return .turkishToEnglish
        } else {
            return .englishToTurkish
        }
    }

    func previewDirection(for text: String) -> TranslationDirection? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return applyReverseOverride(to: detectDirectionUsingNaturalLanguage(for: trimmed))
    }

    func toggleReverseDirection() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        debounceTask?.cancel()
        cancelActiveTranslation()

        isDirectionReversed.toggle()
        currentDirection = previewDirection(for: trimmed)
        beginTranslation()

        debounceTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await translateNow(trimmed)
        }
    }

    // MARK: - Navigation

    func selectNext() {
        guard !matches.isEmpty else { return }
        let nextIndex = min(selectedIndex + 1, matches.count - 1)
        selectedIndex = nextIndex
        selectedMatchID = matches[nextIndex].id
        hasExplicitSelection = true
    }

    func selectPrevious() {
        guard !matches.isEmpty else { return }
        let previousIndex = max(selectedIndex - 1, 0)
        selectedIndex = previousIndex
        selectedMatchID = matches[previousIndex].id
        hasExplicitSelection = true
    }

    func select(id: String) {
        guard let index = matches.firstIndex(where: { $0.id == id }) else { return }
        selectedIndex = index
        selectedMatchID = id
        hasExplicitSelection = true
    }

    // MARK: - Copy

    func copySelected() -> String? {
        if let selectedMatchID, let match = matches.first(where: { $0.id == selectedMatchID }) {
            clipboardWriter.copy(match.translation)
            return match.translation
        }
        guard matches.indices.contains(selectedIndex) else { return nil }
        let text = matches[selectedIndex].translation
        clipboardWriter.copy(text)
        return text
    }

    func copy(id: String) -> String? {
        guard let index = matches.firstIndex(where: { $0.id == id }) else { return nil }
        selectedIndex = index
        selectedMatchID = id
        hasExplicitSelection = true
        let text = matches[index].translation
        clipboardWriter.copy(text)
        return text
    }

    func computeGhostText() -> String {
        autocomplete.suggestion(for: inputText)
    }

    @discardableResult
    func acceptGhostText() -> Bool {
        let ghost = computeGhostText()
        guard !ghost.isEmpty else { return false }
        inputText += ghost
        onInputChanged()
        return true
    }
}

extension TranslationService {
    // MARK: - Translation Orchestration

    @MainActor
    func translateNow(
        _ text: String,
        forcedDirection: TranslationDirection? = nil,
        headless: Bool = false
    ) async {
        guard !Task.isCancelled else { return }

        let settings = settingsProvider()
        let serviceBackends = backendProvider(settings)

        cancelActiveTranslation()
        let generation = nextGeneration()
        appleFailureMessage = nil
        activeServiceProviders = serviceBackends.map(\.provider)

        await withTaskCancellationHandler {
            let direction: TranslationDirection
            if let forcedDirection {
                guard !Task.isCancelled, requestGeneration == generation else { return }
                direction = forcedDirection
                currentDirection = forcedDirection
            } else {
                guard let resolved = await resolveDirection(
                    for: text,
                    backends: serviceBackends,
                    generation: generation
                ) else {
                    return
                }
                guard !Task.isCancelled, requestGeneration == generation else { return }
                direction = resolved
                currentDirection = direction
            }

            await prepareAppleTranslationIfNeeded(
                text: text,
                direction: direction,
                settings: settings,
                generation: generation,
                headless: headless
            )
            guard !Task.isCancelled, requestGeneration == generation else { return }

            var spawnedTasks: [Task<Void, Never>] = []

            if let appleTranslationTask {
                spawnedTasks.append(appleTranslationTask)
            }

            for serviceBackend in serviceBackends {
                let task = Task { @MainActor in
                    let result = await serviceBackend.translate(text: text, direction: direction)
                    guard !Task.isCancelled, requestGeneration == generation else { return }
                    handleBackendCompletion(result, from: serviceBackend.provider)
                    mergeResults()
                }
                serviceBackendTasks.append(task)
                spawnedTasks.append(task)
            }

            mergeResults()

            for task in spawnedTasks {
                await task.value
            }

            guard !Task.isCancelled, requestGeneration == generation else { return }

            mergeResults()
            autocomplete.record(text)
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.requestGeneration == generation else { return }
                self.cancelActiveTranslation()
            }
        }
    }

    /// Fallback path for macOS 15 SwiftUI `.translationTask`.
    @MainActor
    func performAppleTranslation(using session: TranslationSession) async {
        guard let request = appleTranslationRequest else { return }
        let generation = request.generation
        guard requestGeneration == generation else { return }

        do {
            let response = try await session.translate(request.text)
            guard !Task.isCancelled, requestGeneration == generation else { return }
            applyAppleResult(response.targetText, direction: request.direction, generation: generation)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requestGeneration == generation else { return }
            appleTranslationRequest = nil
            appleTranslationInFlight = false
            appleResult = nil
            appleFailureMessage = "Apple Translation failed: \(error.localizedDescription)"
            logger.error("Apple Translation request failed: \(error.localizedDescription)")
            mergeResults()
        }
    }

    @MainActor
    private func applyAppleResult(
        _ targetText: String,
        direction: TranslationDirection,
        generation: UInt64
    ) {
        guard requestGeneration == generation else { return }
        appleResult = TranslationMatch(
            id: "apple-primary",
            translation: targetText,
            matchScore: 1.0,
            contextHint: partOfSpeech(
                for: targetText,
                language: direction.targetNLLanguage
            ),
            isPrimary: true,
            source: .appleTranslation
        )
        translatedText = targetText
        appleFailureMessage = nil
        appleTranslationRequest = nil
        appleTranslationInFlight = false
        mergeResults()
    }

    // MARK: - Result Merging

    @MainActor
    private func mergeResults() {
        var merged: [TranslationMatch] = []

        if let apple = appleResult {
            merged.append(apple)
        }

        let appleTranslationLower = appleResult?.translation.lowercased()
        var seenTranslations = Set(appleTranslationLower.map { [$0] } ?? [])

        for provider in activeServiceProviders {
            guard let backendResults = serviceBackendResults[provider] else { continue }
            for result in backendResults {
                let translationKey = result.translation.lowercased()
                if seenTranslations.contains(translationKey) {
                    continue
                }
                seenTranslations.insert(translationKey)
                merged.append(result)
            }
        }

        let appleFinished = appleResult != nil || (!appleTranslationInFlight && appleTranslationRequest == nil)
        let serviceBackendsFinished = activeServiceProviders.allSatisfy { serviceBackendResults[$0] != nil }

        if let firstTranslation = appleResult?.translation ?? merged.first?.translation {
            translatedText = firstTranslation
            statusMessage = nil
        } else if appleFinished && serviceBackendsFinished {
            translatedText = ""
            statusMessage = failureMessage() ?? "No translation found."
        }

        matches = merged

        if merged.isEmpty {
            selectedIndex = 0
            selectedMatchID = nil
        } else if hasExplicitSelection,
                  let selectedMatchID,
                  let preservedIndex = merged.firstIndex(where: { $0.id == selectedMatchID }) {
            selectedIndex = preservedIndex
        } else {
            selectedIndex = 0
            selectedMatchID = merged[0].id
        }

        if !merged.isEmpty || (appleFinished && serviceBackendsFinished) {
            isTranslating = false
        }
    }

    private func nextGeneration() -> UInt64 {
        requestGeneration &+= 1
        return requestGeneration
    }

    private func cancelActiveTranslation() {
        requestGeneration &+= 1
        appleTranslationTask?.cancel()
        appleTranslationTask = nil
        appleTranslationInFlight = false
        serviceBackendTasks.forEach { $0.cancel() }
        serviceBackendTasks.removeAll()
        appleResult = nil
        appleTranslationRequest = nil
        appleFailureMessage = nil
        serviceBackendResults = [:]
        serviceBackendFailures = [:]
        activeServiceProviders = []
    }

    private func resetVisibleResults() {
        translatedText = ""
        matches = []
        selectedIndex = 0
        selectedMatchID = nil
        hasExplicitSelection = false
        isTranslating = false
        statusMessage = nil
    }

    private func beginTranslation() {
        resetVisibleResults()
        isTranslating = true
    }

    private func applyReverseOverride(to direction: TranslationDirection) -> TranslationDirection {
        isDirectionReversed ? direction.reversed() : direction
    }

    @MainActor
    private func resolveDirection(
        for text: String,
        backends: [any TranslationBackend],
        generation: UInt64
    ) async -> TranslationDirection? {
        guard !Task.isCancelled, requestGeneration == generation else { return nil }
        let fallback = applyReverseOverride(to: detectDirectionUsingNaturalLanguage(for: text))
        currentDirection = fallback

        for backend in backends {
            let detection = await backend.detectDirection(for: text)
            guard !Task.isCancelled, requestGeneration == generation else { return nil }
            switch detection {
            case .detected(let detectedDirection):
                return applyReverseOverride(to: detectedDirection)
            case .unavailable:
                continue
            case .failure(let error):
                guard error != .cancelled else { continue }
                serviceBackendFailures[backend.provider] = error
                logger.error(
                    "Direction detection failed for \(backend.provider.rawValue): \(error.localizedDescription)"
                )
            }
        }

        return fallback
    }

    @MainActor
    private func prepareAppleTranslationIfNeeded(
        text: String,
        direction: TranslationDirection,
        settings: TranslationRuntimeSettings,
        generation: UInt64,
        headless: Bool
    ) async {
        guard settings.usesAppleTranslation else {
            appleTranslationRequest = nil
            appleTranslationInFlight = false
            return
        }

        if headless && !directAppleTranslationSupported {
            appleTranslationRequest = nil
            appleTranslationInFlight = false
            appleFailureMessage =
                "Inline Siri and Shortcuts Apple Translation requires macOS 26 or later. "
                + "Use Open Translator or choose another backend in Settings."
            return
        }

        let isInstalled: Bool
        if installedDirections.contains(direction.langPair) {
            isInstalled = true
        } else {
            let availability = languageAvailabilityProvider()
            let status = await availability.status(
                from: direction.sourceLocaleLanguage,
                to: direction.targetLocaleLanguage
            )
            guard !Task.isCancelled, requestGeneration == generation else { return }
            isInstalled = (status == .installed)
            if isInstalled {
                installedDirections.insert(direction.langPair)
            }
        }

        guard isInstalled else {
            appleTranslationRequest = nil
            appleTranslationInFlight = false
            appleFailureMessage = "Download the \(direction.badgeLabel) Apple language pack in Settings."
            return
        }

        // On macOS 26+, run TranslationSession directly without SwiftUI ViewBridge so it works
        // both in the floating panel and headlessly inside Siri/Shortcuts App Intents.
        if #available(macOS 26.0, *), directAppleTranslationSupported {
            appleTranslationRequest = nil
            appleTranslationInFlight = true
            appleFailureMessage = nil
            appleTranslationTask = Task { @MainActor in
                do {
                    let session: TranslationSession
                    if #available(macOS 26.4, *) {
                        session = TranslationSession(
                            installedSource: direction.sourceLocaleLanguage,
                            target: direction.targetLocaleLanguage,
                            preferredStrategy: .highFidelity
                        )
                    } else {
                        session = TranslationSession(
                            installedSource: direction.sourceLocaleLanguage,
                            target: direction.targetLocaleLanguage
                        )
                    }
                    let response = try await session.translate(text)
                    guard !Task.isCancelled, requestGeneration == generation else { return }
                    applyAppleResult(response.targetText, direction: direction, generation: generation)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, requestGeneration == generation else { return }
                    appleTranslationInFlight = false
                    appleResult = nil
                    appleFailureMessage = "Apple Translation failed: \(error.localizedDescription)"
                    logger.error("Apple Translation request failed: \(error.localizedDescription)")
                    mergeResults()
                }
            }
            return
        }

        var configuration = lastAppleConfigurations[direction.langPair]
            ?? TranslationSession.Configuration(
                source: direction.sourceLocaleLanguage,
                target: direction.targetLocaleLanguage
            )
        configuration.invalidate()
        lastAppleConfigurations[direction.langPair] = configuration
        appleTranslationRequest = AppleTranslationRequest(
            generation: generation,
            text: text,
            direction: direction,
            configuration: configuration
        )
        appleFailureMessage = nil
    }

    private func handleBackendCompletion(
        _ result: TranslationBackendTranslationResult,
        from provider: TranslationServiceProvider
    ) {
        switch result {
        case .success(let backendMatches):
            serviceBackendResults[provider] = backendMatches
            serviceBackendFailures.removeValue(forKey: provider)
        case .failure(let error):
            serviceBackendResults[provider] = []
            if error != .cancelled {
                serviceBackendFailures[provider] = error
                logger.error("Translation failed for \(provider.rawValue): \(error.localizedDescription)")
            }
        }
    }

    private func failureMessage() -> String? {
        if let appleFailureMessage, activeServiceProviders.isEmpty {
            return appleFailureMessage
        }

        if activeServiceProviders.count == 1,
           let provider = activeServiceProviders.first,
           let backendFailure = serviceBackendFailures[provider] {
            return "\(provider.label): \(backendFailure.localizedDescription)"
        }

        if let appleFailureMessage, !serviceBackendFailures.isEmpty {
            return appleFailureMessage
        }

        return serviceBackendFailures.first?.value.localizedDescription
    }

    private static func liveBackends(for settings: TranslationRuntimeSettings) -> [any TranslationBackend] {
        guard let serviceProvider = settings.serviceProvider else {
            return []
        }

        switch serviceProvider {
        case .appleIntelligence:
            return [AppleIntelligenceBackend()]
        case .myMemory:
            return [MyMemoryBackend()]
        case .google:
            return [GoogleTranslateBackend(apiKey: settings.trimmedGoogleAPIKey)]
        }
    }
}
