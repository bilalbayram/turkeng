import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

enum AppleIntelligenceStatus: Equatable, Sendable {
    case available
    case unavailable(reason: String)

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    var label: String {
        switch self {
        case .available:
            "Available on-device"
        case .unavailable(let reason):
            reason
        }
    }

    static func current() -> Self {
#if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                let supportsTurkish = model.supportsLocale(Locale(identifier: "tr"))
                let supportsEnglish = model.supportsLocale(Locale(identifier: "en"))
                if !supportsTurkish || !supportsEnglish {
                    return .unavailable(reason: "Apple Intelligence does not support Turkish and English on this Mac.")
                }
                return .available
            case .unavailable(.deviceNotEligible):
                return .unavailable(reason: "Requires Apple Silicon with Apple Intelligence support.")
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable(reason: "Enable Apple Intelligence in System Settings.")
            case .unavailable(.modelNotReady):
                return .unavailable(reason: "On-device Apple Intelligence model is downloading.")
            @unknown default:
                return .unavailable(reason: "Apple Intelligence is currently unavailable.")
            }
        }
#endif
        return .unavailable(reason: "Requires macOS 26 or later.")
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable(description: "Natural Turkish-English translation with a primary result and distinct contextual alternatives.")
private struct StructuredTranslationOutput {
    @Guide(description: "Most natural, accurate primary translation in the target language. Return only the translation.")
    var primaryTranslation: String

    @Guide(description: "Optional 1-word part of speech or register tag such as Noun, Verb, Idiom, Casual, or Formal. Empty string if none.")
    var primaryHint: String

    @Guide(
        description: "Up to 3 distinct alternative phrasings in the target language with different nuances or registers.",
        .maximumCount(3)
    )
    var alternatives: [StructuredTranslationAlternative]
}

@available(macOS 26.0, *)
@Generable
private struct StructuredTranslationAlternative {
    @Guide(description: "Alternative translation in the target language.")
    var text: String

    @Guide(description: "Short 1-2 word nuance tag such as Formal, Casual, Idiomatic, Literal, or Concise.")
    var nuance: String
}

/// Coalesces prewarming and retains one prepared session for a single translation request
/// so independent queries never share conversation history or duplicate prewarm work.
@available(macOS 26.0, *)
private actor AppleIntelligenceSessionPool {
    static let shared = AppleIntelligenceSessionPool()

    private var readySession: LanguageModelSession?
    private var prewarmTask: Task<Void, Never>?

    func prewarm(instructions: String) {
        guard readySession == nil, prewarmTask == nil else { return }
        prewarmTask = Task(priority: .utility) {
            guard AppleIntelligenceStatus.current().isAvailable else {
                self.finishPrewarm(session: nil)
                return
            }
            let session = LanguageModelSession(instructions: instructions)
            session.prewarm()
            self.finishPrewarm(session: session)
        }
    }

    func takeSession(instructions: String) -> LanguageModelSession {
        let session: LanguageModelSession
        if let prepared = readySession {
            readySession = nil
            session = prepared
        } else {
            session = LanguageModelSession(instructions: instructions)
        }
        // Prepare a fresh single-use session in the background for the next query.
        prewarm(instructions: instructions)
        return session
    }

    private func finishPrewarm(session: LanguageModelSession?) {
        if readySession == nil, let session {
            readySession = session
        }
        prewarmTask = nil
    }
}
#endif

struct AppleIntelligenceBackend: TranslationBackend {
    let provider: TranslationServiceProvider = .appleIntelligence

    private static let instructions = """
        You are an expert Turkish and English translator.
        Translate faithfully and naturally into the requested target language.
        Preserve tone, idioms, and punctuation. Do not add explanations or quotation marks.
        Provide up to 3 genuinely distinct alternatives only when useful nuances or registers exist.
        """

    /// Coalesced background prewarm of one single-use on-device session.
    static func prewarmIfAvailable() {
#if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            Task(priority: .utility) {
                await AppleIntelligenceSessionPool.shared.prewarm(instructions: instructions)
            }
        }
#endif
    }

    func translate(
        text: String,
        direction: TranslationDirection
    ) async -> TranslationBackendTranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success([]) }

        switch AppleIntelligenceStatus.current() {
        case .unavailable(let reason):
            return .failure(.appleIntelligenceUnavailable(reason))
        case .available:
            break
        }

#if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let sourceName = direction == .turkishToEnglish ? "Turkish" : "English"
            let targetName = direction == .turkishToEnglish ? "English" : "Turkish"
            let prompt = "Translate from \(sourceName) to \(targetName):\n\(trimmed)"

            do {
                let session = await AppleIntelligenceSessionPool.shared.takeSession(
                    instructions: Self.instructions
                )
                guard !Task.isCancelled else { return .failure(.cancelled) }

                let response = try await session.respond(
                    to: prompt,
                    generating: StructuredTranslationOutput.self,
                    options: GenerationOptions(temperature: 0.2)
                )
                guard !Task.isCancelled else { return .failure(.cancelled) }

                let matches = Self.matches(from: response.content, direction: direction)
                guard !matches.isEmpty else {
                    return .failure(.appleIntelligenceFailed("Apple Intelligence returned no translation."))
                }
                return .success(matches)
            } catch is CancellationError {
                return .failure(.cancelled)
            } catch {
                return .failure(Self.mapError(error))
            }
        }
#endif
        return .failure(.appleIntelligenceUnavailable("Requires macOS 26 or later."))
    }

#if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func mapError(_ error: Error) -> TranslationBackendError {
        if #available(macOS 27.0, *), let modelError = error as? LanguageModelError {
            switch modelError {
            case .contextSizeExceeded:
                return .appleIntelligenceFailed("Text is too long for on-device Apple Intelligence.")
            case .guardrailViolation, .refusal:
                return .appleIntelligenceFailed("Apple Intelligence declined to translate this text.")
            case .unsupportedLanguageOrLocale:
                return .appleIntelligenceUnavailable("Apple Intelligence does not support this language on this Mac.")
            case .rateLimited:
                return .appleIntelligenceFailed("Apple Intelligence is busy. Try again in a moment.")
            case .timeout:
                return .appleIntelligenceFailed("Apple Intelligence timed out.")
            default:
                return .appleIntelligenceFailed(modelError.localizedDescription)
            }
        }

        if let generationError = error as? LanguageModelSession.GenerationError {
            return .appleIntelligenceFailed(generationError.localizedDescription)
        }

        return .appleIntelligenceFailed(error.localizedDescription)
    }

    @available(macOS 26.0, *)
    private static func matches(
        from output: StructuredTranslationOutput,
        direction: TranslationDirection
    ) -> [TranslationMatch] {
        var results: [TranslationMatch] = []
        var seen = Set<String>()

        let primaryText = output.primaryTranslation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primaryText.isEmpty {
            let key = primaryText.lowercased()
            seen.insert(key)
            let cleanedHint = output.primaryHint.trimmingCharacters(in: .whitespacesAndNewlines)
            let hint = cleanedHint.isEmpty
                ? partOfSpeech(for: primaryText, language: direction.targetNLLanguage)
                : cleanedHint
            results.append(
                TranslationMatch(
                    id: "apple-ai-\(direction.langPair)-0-\(key)",
                    translation: primaryText,
                    matchScore: 1.0,
                    contextHint: hint,
                    isPrimary: false,
                    source: .appleIntelligence
                )
            )
        }

        for (index, alt) in output.alternatives.prefix(3).enumerated() {
            let altText = alt.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !altText.isEmpty else { continue }
            let key = altText.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)

            let cleanedNuance = alt.nuance.trimmingCharacters(in: .whitespacesAndNewlines)
            let score = max(0.80, 0.95 - Double(index) * 0.05)
            results.append(
                TranslationMatch(
                    id: "apple-ai-\(direction.langPair)-\(index + 1)-\(key)",
                    translation: altText,
                    matchScore: score,
                    contextHint: cleanedNuance.isEmpty ? nil : cleanedNuance,
                    isPrimary: false,
                    source: .appleIntelligence
                )
            )
        }

        return results
    }
#endif
}
