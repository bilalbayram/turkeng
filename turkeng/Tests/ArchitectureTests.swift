import Foundation
import Testing
import Translation
@testable import turkeng

struct ArchitectureTests {
    @Test
    @MainActor
    func translationServiceUsesInjectedBackendContracts() async {
        let backend = StubTranslationBackend(
            provider: .google,
            translationResult: .success([
                TranslationMatch(
                    id: "google-en|tr-merhaba",
                    translation: "merhaba",
                    matchScore: 1.0,
                    contextHint: nil,
                    isPrimary: false
                )
            ]),
            directionResult: .detected(.englishToTurkish)
        )
        let apiKey = ""

        let service = TranslationService(
            settingsProvider: {
                TranslationRuntimeSettings(
                    usesAppleTranslation: false,
                    serviceProvider: .google,
                    googleAPIKey: apiKey
                )
            },
            backendProvider: { _ in [backend] }
        )

        await service.translateNow("hello")

        #expect(service.currentDirection == .englishToTurkish)
        #expect(service.translatedText == "merhaba")
        #expect(service.matches.map(\.translation) == ["merhaba"])
        #expect(service.statusMessage == nil)
        #expect(!service.isTranslating)
    }

    @Test
    @MainActor
    func translationServiceSurfacesExplicitBackendFailures() async {
        let backend = StubTranslationBackend(
            provider: .google,
            translationResult: .failure(.missingAPIKey),
            directionResult: .failure(.missingAPIKey)
        )

        let service = TranslationService(
            settingsProvider: {
                TranslationRuntimeSettings(
                    usesAppleTranslation: false,
                    serviceProvider: .google,
                    googleAPIKey: ""
                )
            },
            backendProvider: { _ in [backend] }
        )

        await service.translateNow("hello")

        #expect(service.matches.isEmpty)
        #expect(service.statusMessage?.contains("API key") == true)
        #expect(!service.isTranslating)
    }

    @Test
    func appSettingsReadsLegacyBackendPreference() {
        let suiteName = "AppSettingsTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated defaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set("appleAndGoogle", forKey: "backend")

        let settings = AppSettings(userDefaults: defaults)

        #expect(settings.translationMode == .appleWithGoogle)

        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test
    @MainActor
    func updateCheckerShowsManualFailureFeedback() async {
        let alertPresenter = UpdateAlertPresenterSpy()
        let checker = UpdateChecker(
            currentVersion: "1.0.0",
            releaseFetcher: { .failure(.networkFailure("offline")) },
            alertPresenter: alertPresenter
        )

        await checker.checkForUpdates()

        #expect(alertPresenter.failureMessage == "The update request failed: offline")
    }

    @Test
    @MainActor
    func updateCheckerSkipsRecentLaunchChecks() async {
        let suiteName = "UpdateCheckerTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated defaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)

        let now = Date()
        defaults.set(now, forKey: "lastUpdateCheckDate")

        let alertPresenter = UpdateAlertPresenterSpy()
        var fetchCalls = 0
        let checker = UpdateChecker(
            currentVersion: "1.0.0",
            userDefaults: defaults,
            now: { now },
            releaseFetcher: {
                fetchCalls += 1
                return .failure(.networkFailure("should not be called"))
            },
            alertPresenter: alertPresenter
        )

        await checker.checkOnLaunchIfNeeded()

        #expect(fetchCalls == 0)
        #expect(alertPresenter.failureMessage == nil)

        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test
    func appleIntelligenceModesWireExpectedRuntimeSettings() {
        let combined = TranslationMode.appleWithIntelligence.runtimeSettings(googleAPIKey: "")
        #expect(combined.usesAppleTranslation)
        #expect(combined.serviceProvider == .appleIntelligence)

        let aiOnly = TranslationMode.appleIntelligenceOnly.runtimeSettings(googleAPIKey: "")
        #expect(!aiOnly.usesAppleTranslation)
        #expect(aiOnly.serviceProvider == .appleIntelligence)
    }

    @Test
    @MainActor
    func translationServiceHonorsForcedDirectionForIntents() async {
        let backend = StubTranslationBackend(
            provider: .appleIntelligence,
            translationResult: .success([
                TranslationMatch(
                    id: "ai-1",
                    translation: "hello",
                    matchScore: 1.0,
                    contextHint: "Casual",
                    isPrimary: false,
                    source: .appleIntelligence
                )
            ]),
            directionResult: .unavailable
        )

        let service = TranslationService(
            settingsProvider: {
                TranslationRuntimeSettings(
                    usesAppleTranslation: false,
                    serviceProvider: .appleIntelligence,
                    googleAPIKey: ""
                )
            },
            backendProvider: { _ in [backend] }
        )

        await service.translateNow("selam", forcedDirection: .turkishToEnglish)

        #expect(service.currentDirection == .turkishToEnglish)
        #expect(service.translatedText == "hello")
        #expect(service.matches.first?.source == .appleIntelligence)
    }

    @Test
    func intentDirectionOptionMapsToTranslationDirection() {
        #expect(TranslationDirectionOption.auto.forcedDirection == nil)
        #expect(TranslationDirectionOption.turkishToEnglish.forcedDirection == .turkishToEnglish)
        #expect(TranslationDirectionOption.englishToTurkish.forcedDirection == .englishToTurkish)
    }

    @Test
    @MainActor
    func headlessAppleOnlyFailsActionablyWhenDirectSessionUnavailable() async {
        let service = TranslationService(
            directAppleTranslationSupported: false,
            settingsProvider: {
                TranslationMode.appleOnly.runtimeSettings(googleAPIKey: "")
            }
        )

        await service.translateNow("hello", headless: true)

        #expect(service.matches.isEmpty)
        #expect(service.statusMessage?.contains("macOS 26") == true)
        #expect(!service.isTranslating)
    }

    @Test
    @MainActor
    func explicitSelectionSurvivesMergeReordering() async {
        let fastBackend = DelayedStubBackend(
            provider: .myMemory,
            delay: .milliseconds(5),
            matches: [
                TranslationMatch(id: "m1", translation: "first", matchScore: 0.95, contextHint: nil, isPrimary: false),
                TranslationMatch(id: "m2", translation: "second", matchScore: 0.90, contextHint: nil, isPrimary: false)
            ]
        )
        let slowBackend = DelayedStubBackend(
            provider: .appleIntelligence,
            delay: .milliseconds(80),
            matches: [
                TranslationMatch(id: "ai0", translation: "top", matchScore: 1.0, contextHint: nil, isPrimary: false)
            ]
        )
        let clipboard = RecordingClipboardWriter()
        let service = TranslationService(
            settingsProvider: {
                TranslationRuntimeSettings(
                    usesAppleTranslation: false,
                    serviceProvider: .myMemory,
                    googleAPIKey: ""
                )
            },
            backendProvider: { _ in [slowBackend, fastBackend] },
            clipboardWriter: clipboard
        )

        let task = Task { @MainActor in
            await service.translateNow("hello")
        }

        // Wait until fastBackend has populated matches, then explicitly select "second".
        try? await Task.sleep(for: .milliseconds(30))
        service.selectNext()
        #expect(service.selectedMatchID == "m2")

        await task.value

        // After slowBackend prepends "top", explicit selection must still target "m2" ("second").
        #expect(service.selectedMatchID == "m2")
        #expect(service.copySelected() == "second")
        #expect(clipboard.lastCopied == "second")
    }

    @Test
    @MainActor
    func callerCancellationCancelsPendingBackendAndSkipsStalePublish() async {
        let delayed = DelayedStubBackend(
            provider: .myMemory,
            delay: .milliseconds(250),
            matches: [
                TranslationMatch(id: "m1", translation: "stale", matchScore: 1.0, contextHint: nil, isPrimary: false)
            ]
        )
        let service = TranslationService(
            settingsProvider: {
                TranslationRuntimeSettings(
                    usesAppleTranslation: false,
                    serviceProvider: .myMemory,
                    googleAPIKey: ""
                )
            },
            backendProvider: { _ in [delayed] }
        )

        let caller = Task { @MainActor in
            await service.translateNow("hello")
        }

        try? await Task.sleep(for: .milliseconds(25))
        caller.cancel()
        await caller.value

        try? await Task.sleep(for: .milliseconds(40))
        #expect(service.matches.isEmpty)
        #expect(service.translatedText.isEmpty)
    }

    @Test
    @MainActor
    func settingsChangeRefreshesVisibleQueryWithNewBackend() async {
        var activeProvider: TranslationServiceProvider = .myMemory
        let service = TranslationService(
            debounceDuration: .milliseconds(5),
            settingsProvider: {
                TranslationRuntimeSettings(
                    usesAppleTranslation: false,
                    serviceProvider: activeProvider,
                    googleAPIKey: ""
                )
            },
            backendProvider: { settings in
                let label = settings.serviceProvider == .appleIntelligence ? "ai-result" : "mm-result"
                return [
                    StubTranslationBackend(
                        provider: settings.serviceProvider ?? .myMemory,
                        translationResult: .success([
                            TranslationMatch(
                                id: label,
                                translation: label,
                                matchScore: 1.0,
                                contextHint: nil,
                                isPrimary: false
                            )
                        ]),
                        directionResult: .detected(.englishToTurkish)
                    )
                ]
            }
        )

        service.inputText = "hello"
        await service.translateNow("hello")
        #expect(service.translatedText == "mm-result")

        activeProvider = .appleIntelligence
        service.handleSettingsChanged(isPanelVisible: true)
        try? await Task.sleep(for: .milliseconds(40))

        #expect(service.translatedText == "ai-result")
    }

    @Test
    func externalHandoffStoreConsumesOnceAndExpiresStalePayloads() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("turkeng-handoff-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ExternalHandoffStore(directoryURL: dir, maxAge: 10)
        let now = Date()
        let token = store.write(text: "merhaba dünya", now: now)

        #expect(token != nil)
        #expect(store.consume(token: token, now: now.addingTimeInterval(2)) == "merhaba dünya")
        #expect(store.consume(token: token, now: now.addingTimeInterval(3)) == nil)

        let expiredToken = store.write(text: "old", now: now)
        #expect(store.consume(token: expiredToken, now: now.addingTimeInterval(60)) == nil)

        // Invalid token is rejected without touching files; subsequent write cleans up expired payloads.
        #expect(store.consume(token: "../escape", now: now) == nil)
        let staleToken = store.write(text: "abandoned", now: now)
        #expect(staleToken != nil)
        _ = store.write(text: "fresh", now: now.addingTimeInterval(60))
        let remainingFiles = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        #expect(remainingFiles.count == 1)
    }

    @Test
    @MainActor
    func resetAfterSettingsChangeDoesNotRestoreStaleDirection() async {
        let service = TranslationService(
            settingsProvider: {
                TranslationRuntimeSettings(
                    usesAppleTranslation: false,
                    serviceProvider: .myMemory,
                    googleAPIKey: ""
                )
            },
            backendProvider: { _ in
                [
                    DelayedStubBackend(
                        provider: .myMemory,
                        delay: .milliseconds(20),
                        matches: [
                            TranslationMatch(id: "m1", translation: "merhaba", matchScore: 1.0, contextHint: nil, isPrimary: false)
                        ]
                    )
                ]
            }
        )

        service.inputText = "hello"
        service.handleSettingsChanged(isPanelVisible: true)
        service.reset()

        try? await Task.sleep(for: .milliseconds(50))
        #expect(service.currentDirection == nil)
        #expect(service.matches.isEmpty)
        #expect(service.translatedText.isEmpty)
    }

    @Test
    func appSettingsPersistsInitialBackendSelection() {
        let suiteName = "AppSettingsPersistTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated defaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(userDefaults: defaults)
        let persisted = defaults.string(forKey: "translationEngine")

        #expect(persisted == settings.translationMode.rawValue)
    }

    @Test
    @MainActor
    func consecutiveMacOS15ConfigurationsAdvanceVersionAndDoNotCompareEqual() async {
        // Only runs when the English -> Turkish Apple pack is installed on the host.
        let availability = LanguageAvailability()
        let status = await availability.status(
            from: Locale.Language(identifier: "en"),
            to: Locale.Language(identifier: "tr")
        )
        guard status == .installed else { return }

        let service = TranslationService(
            directAppleTranslationSupported: false,
            settingsProvider: { TranslationMode.appleOnly.runtimeSettings(googleAPIKey: "") }
        )

        await service.translateNow("hello", forcedDirection: .englishToTurkish)
        let firstConfig = service.appleTranslationConfiguration

        await service.translateNow("world", forcedDirection: .englishToTurkish)
        let secondConfig = service.appleTranslationConfiguration

        #expect(firstConfig != nil)
        #expect(secondConfig != nil)
        #expect(firstConfig != secondConfig)
        if let firstConfig, let secondConfig {
            #expect(secondConfig.version > firstConfig.version)
        }
    }

    @Test
    @MainActor
    func duplicateProcessDefersTerminationWhileInlineIntentIsActive() {
        let router = TurkengIntentRouter()
        var forwardedTexts: [String?] = []
        var observedCounts: [Int] = []
        router.registerOpenPanelHandler { forwardedTexts.append($0) }
        router.registerInlineIntentStateHandler { observedCounts.append($0) }

        #expect(router.canTerminateDuplicateProcess)

        router.beginInlineIntent()
        #expect(!router.canTerminateDuplicateProcess)

        // A concurrent Open Translator handoff runs while the inline intent is active,
        // yet duplicate-process termination remains blocked until the inline intent finishes.
        router.openPanel(with: "merhaba")
        #expect(forwardedTexts == ["merhaba"])
        #expect(!router.canTerminateDuplicateProcess)

        router.endInlineIntent()
        #expect(router.canTerminateDuplicateProcess)
        #expect(observedCounts == [1, 0])
    }
}

private final class RecordingClipboardWriter: TranslationClipboardWriting {
    private(set) var lastCopied: String?

    func copy(_ text: String) {
        lastCopied = text
    }
}

private struct DelayedStubBackend: TranslationBackend {
    let provider: TranslationServiceProvider
    let delay: Duration
    let matches: [TranslationMatch]

    func translate(text: String, direction: TranslationDirection) async -> TranslationBackendTranslationResult {
        do {
            try await Task.sleep(for: delay)
            try Task.checkCancellation()
            return .success(matches)
        } catch {
            return .failure(.cancelled)
        }
    }
}

private struct StubTranslationBackend: TranslationBackend {
    let provider: TranslationServiceProvider
    let translationResult: TranslationBackendTranslationResult
    let directionResult: TranslationDirectionDetectionResult

    func translate(text: String, direction: TranslationDirection) async -> TranslationBackendTranslationResult {
        translationResult
    }

    func detectDirection(for text: String) async -> TranslationDirectionDetectionResult {
        directionResult
    }
}

@MainActor
private final class UpdateAlertPresenterSpy: UpdateAlertPresenting {
    private(set) var failureMessage: String?

    func showUpdateAvailable(version: String, currentVersion: String, downloadURL: String) {}
    func showUpToDate(currentVersion: String) {}

    func showFailure(message: String) {
        failureMessage = message
    }
}
