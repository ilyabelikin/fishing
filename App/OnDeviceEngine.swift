import Foundation
import FoundationModels
import os

/// Insight generation on Apple's on-device Foundation Model — the free, private
/// alternative to the Claude path. Mirrors the same batch (observation /
/// suggestion / quote / emotion) and synthesis (pattern) shapes via `@Generable`
/// structured output, so the rest of the app doesn't care which engine ran.
enum OnDeviceEngine {
  private static let logger = Logger(subsystem: "app.fishingforinsights", category: "OnDeviceEngine")

  struct OnDeviceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  /// Whether this device can run the on-device model (Apple Intelligence).
  static var isAvailable: Bool {
    SystemLanguageModel.default.isAvailable
  }

  /// Analyzes one transcript slice into observation/suggestion/quote/emotion pills.
  static func analyze(transcript: String, ambientEvents: [String]) async throws -> [InsightPill] {
    let model = SystemLanguageModel.default
    guard model.isAvailable else {
      throw OnDeviceError(message: "On-device intelligence isn’t available here. Switch to Claude in Settings.")
    }

    let eventSummary = ambientEvents.isEmpty ? "none noted" : ambientEvents.joined(separator: ", ")
    let prompt = """
    Transcript slice:
    \(transcript)

    Ambient sounds noticed recently: \(eventSummary)
    """

    do {
      let session = LanguageModelSession(model: model, instructions: batchInstructions)
      let result = try await session.respond(to: prompt, generating: GeneratedInsights.self)
      return result.content.insights.compactMap { $0.toPill() }
    } catch {
      logger.error("On-device analyze failed: \(error.localizedDescription, privacy: .public)")
      throw OnDeviceError(message: "On-device analysis failed. You can switch to Claude in Settings.")
    }
  }

  /// The wider-pattern synthesis pass over every batch insight, plus a short
  /// session title.
  static func synthesize(insights: [InsightPill], ambientEvents: [String]) async throws -> SessionSynthesis {
    let model = SystemLanguageModel.default
    guard model.isAvailable else {
      throw OnDeviceError(message: "On-device intelligence isn’t available here.")
    }

    let fragments = insights.map { "- [\($0.kind.rawValue)] \($0.text)" }.joined(separator: "\n")
    guard !fragments.isEmpty else { return SessionSynthesis(title: nil, patterns: []) }

    let eventSummary = ambientEvents.isEmpty ? "none noted" : ambientEvents.joined(separator: ", ")
    let prompt = """
    Insight fragments gathered across the session:
    \(fragments)

    Ambient sounds noticed during the session: \(eventSummary)
    """

    do {
      let session = LanguageModelSession(model: model, instructions: synthesisInstructions)
      let result = try await session.respond(to: prompt, generating: GeneratedPatterns.self)
      let patterns = result.content.patterns.compactMap { pattern -> InsightPill? in
        let text = pattern.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : InsightPill(kind: .pattern, text: text)
      }
      let title = result.content.title.trimmingCharacters(in: .whitespacesAndNewlines)
      return SessionSynthesis(title: title.isEmpty ? nil : title, patterns: patterns)
    } catch {
      logger.error("On-device synthesize failed: \(error.localizedDescription, privacy: .public)")
      return SessionSynthesis(title: nil, patterns: [])
    }
  }

  private static let batchInstructions = """
  You analyze a slice of an ongoing transcript of ambient conversation captured \
  passively by a listening app. It is one segment of a longer session, so focus \
  only on what THIS slice contains. Extract short, pill-sized insights:
  - observation: something notable in this slice — a fact, a decision, a \
    dynamic — as a short declarative phrase.
  - suggestion: a concrete, actionable next step or piece of advice implied by \
    this slice, phrased as guidance.
  - quote: an especially interesting line, quoted VERBATIM from the transcript \
    using its exact words. Only include one if a line genuinely stands out — \
    never paraphrase or fabricate.
  - emotion: one read on the emotional tone of this slice.

  Keep observation, suggestion, and emotion under 8 words each; a quote may be a \
  short verbatim excerpt (about 12 words max). Produce at most 2 observations, 2 \
  suggestions, 2 quotes, and 1 emotion. If the slice is empty, too short, or has \
  no real content, return an empty list — do not invent insights or fabricate \
  quotes.
  """

  private static let synthesisInstructions = """
  You are given a list of short insight fragments — observations, suggestions, \
  quotes, and emotional reads — gathered across one passive listening session. \
  Do two things:
  1. title: name the session in 2-5 words, like a chapter heading — e.g. \
     "Conversation about roses". No date, no quotes.
  2. patterns: identify the WIDER patterns — overarching themes, the arc or \
     dynamic of the engagement, or things that only emerge from the whole set. \
     Each goes in "text", under 10 words, as a short declarative phrase. At \
     most 3. If the fragments are too sparse to support a real pattern, return \
     an empty list — do not pad or restate fragments.
  """
}

// MARK: - Generable shapes (mirror the Claude JSON schemas)

@Generable
struct GeneratedInsights {
  @Guide(description: "The insights found in this transcript slice; empty if none.")
  var insights: [GeneratedInsight]
}

@Generable
struct GeneratedInsight {
  @Guide(description: "The category. Exactly one of: observation, suggestion, quote, emotion.")
  var kind: String
  @Guide(description: "The insight text. Under 8 words, except a quote may be a short verbatim excerpt.")
  var text: String

  /// Maps to an `InsightPill`, dropping anything with an unknown category, the
  /// synthesis-only `pattern` kind, or empty text.
  func toPill() -> InsightPill? {
    guard let kind = InsightPill.Kind(rawValue: kind.lowercased()), kind != .pattern else {
      return nil
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : InsightPill(kind: kind, text: trimmed)
  }
}

@Generable
struct GeneratedPatterns {
  @Guide(description: "A 2-5 word title naming the session, like a chapter heading. No date.")
  var title: String
  @Guide(description: "Wider patterns across the whole session; empty if none stand out.")
  var patterns: [GeneratedPattern]
}

@Generable
struct GeneratedPattern {
  @Guide(description: "A wider pattern or theme, under 10 words, as a short declarative phrase.")
  var text: String
}
