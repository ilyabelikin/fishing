import Foundation
import Security
import os

/// Minimal Keychain wrapper for the user's own Anthropic API key. Calls go
/// straight from this device to Anthropic — there's no backend, and the key
/// never leaves the device except in the `x-api-key` header of requests it
/// authorizes itself.
enum Keychain {
  private static let service = "app.fishingforinsights.claude"
  private static let account = "anthropic-api-key"

  static func readAPIKey() -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]

    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
          let data = item as? Data,
          let key = String(data: data, encoding: .utf8) else {
      return nil
    }

    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  @discardableResult
  static func saveAPIKey(_ key: String) -> Bool {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return deleteAPIKey()
    }

    deleteAPIKey()

    let attributes: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecValueData as String: Data(trimmed.utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]

    return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
  }

  @discardableResult
  static func deleteAPIKey() -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]

    let status = SecItemDelete(query as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }
}

/// Sends a session's transcript + ambient sound events to Claude and turns
/// the response into pill-sized insights: topics discussed, notable points,
/// and an emotional-tone read.
enum InsightService {
  private static let logger = Logger(subsystem: "app.fishingforinsights", category: "InsightService")
  private static let model = "claude-sonnet-5"

  private static let system = """
  You analyze a slice of an ongoing transcript of ambient conversation captured \
  passively by a listening app. It is one segment of a longer session, so focus \
  only on what THIS slice contains. Extract short, pill-sized insights the user \
  can scan at a glance:
  - "observation": something notable in this slice — a fact, a decision, a \
    dynamic — as a short declarative phrase.
  - "suggestion": a concrete, actionable next step or piece of advice implied by \
    this slice, phrased as guidance.
  - "quote": an especially interesting, revealing, or memorable line, quoted \
    VERBATIM from the transcript using its exact words. Only include one if a \
    line genuinely stands out — never paraphrase or fabricate.
  - "emotion": one read on the emotional tone of this slice.

  Keep observation, suggestion, and emotion under 8 words each; a quote may run \
  a little longer but must be a short verbatim excerpt (about 12 words max). \
  Produce at most 2 observations, 2 suggestions, 2 quotes, and 1 emotion for \
  this slice. If the slice is empty, too short, or has no real content, return \
  an empty list — do not invent insights or fabricate quotes.
  """

  private static let schema: [String: Any] = [
    "type": "object",
    "properties": [
      "insights": [
        "type": "array",
        "items": [
          "type": "object",
          "properties": [
            "kind": ["type": "string", "enum": ["observation", "suggestion", "quote", "emotion"]],
            "text": ["type": "string"],
          ],
          "required": ["kind", "text"],
          "additionalProperties": false,
        ],
      ],
    ],
    "required": ["insights"],
    "additionalProperties": false,
  ]

  private static let synthesisSystem = """
  You are given a list of short insight fragments — observations, suggestions, \
  quotes, and emotional reads — gathered across one passive listening session. \
  Do two things:

  1. "title": name the session in 2-5 words, like a chapter heading — e.g. \
     "Conversation about roses" or "Planning the NY move". No date, no quotes.
  2. "patterns": step back and identify the WIDER patterns — overarching \
     themes, the arc or dynamic of the engagement, or things that only emerge \
     from the whole set. Each goes in "text", under 10 words, as a short \
     declarative phrase. At most 3. If the fragments are too sparse to support \
     a real pattern, return an empty list — do not pad or restate fragments.
  """

  private static let synthesisSchema: [String: Any] = [
    "type": "object",
    "properties": [
      "title": ["type": "string"],
      "patterns": [
        "type": "array",
        "items": [
          "type": "object",
          "properties": [
            "text": ["type": "string"],
          ],
          "required": ["text"],
          "additionalProperties": false,
        ],
      ],
    ],
    "required": ["title", "patterns"],
    "additionalProperties": false,
  ]

  struct InsightServiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  /// Analyzes one slice of the transcript into topic/point/emotion pills. Used
  /// for the incremental batches fired while a session is still listening.
  static func analyze(transcript: String, ambientEvents: [String]) async throws -> [InsightPill] {
    let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return []
    }

    if EngineStore.selectedEngine() == .onDevice {
      return try await OnDeviceEngine.analyze(transcript: trimmed, ambientEvents: ambientEvents)
    }

    let eventSummary = ambientEvents.isEmpty
      ? "none noted"
      : ambientEvents.joined(separator: ", ")

    let prompt = """
    Transcript slice:
    \(trimmed)

    Ambient sounds noticed recently: \(eventSummary)
    """

    let data = try await complete(system: system, prompt: prompt, schema: schema)
    return try insights(from: data)
  }

  /// The end-of-session synthesis pass: feeds every batch insight back to the
  /// engine and asks for the wider patterns across the whole engagement AND a
  /// short session title (so naming a saved recording needs no extra call).
  static func synthesize(insights: [InsightPill], ambientEvents: [String]) async throws -> SessionSynthesis {
    let fragments = insights
      .map { "- [\($0.kind.rawValue)] \($0.text)" }
      .joined(separator: "\n")
    guard !fragments.isEmpty else { return SessionSynthesis(title: nil, patterns: []) }

    if EngineStore.selectedEngine() == .onDevice {
      return try await OnDeviceEngine.synthesize(insights: insights, ambientEvents: ambientEvents)
    }

    let eventSummary = ambientEvents.isEmpty
      ? "none noted"
      : ambientEvents.joined(separator: ", ")

    let prompt = """
    Insight fragments gathered across the session:
    \(fragments)

    Ambient sounds noticed during the session: \(eventSummary)
    """

    let data = try await complete(system: synthesisSystem, prompt: prompt, schema: synthesisSchema)
    return try synthesis(from: data)
  }

  /// A lightweight connectivity/credential check for the stored Claude key —
  /// used by Settings' "Test key" button. Throws with a readable message on
  /// any failure.
  static func testAPIKey() async throws {
    _ = try await complete(
      system: "You are a connectivity check.",
      prompt: "Reply with OK.",
      schema: nil,
      maxTokens: 4
    )
  }

  /// Shared request path: POSTs one message to Claude and returns the raw
  /// response data for the caller to decode. Pass a `schema` to constrain the
  /// output to JSON matching it, or `nil` for a plain reply.
  private static func complete(
    system: String,
    prompt: String,
    schema: [String: Any]?,
    maxTokens: Int = 1_024
  ) async throws -> Data {
    guard let apiKey = Keychain.readAPIKey(), !apiKey.isEmpty else {
      throw InsightServiceError(message: "Add your Claude API key in Settings to see insights.")
    }

    var body: [String: Any] = [
      "model": model,
      "max_tokens": maxTokens,
      "system": system,
      "messages": [["role": "user", "content": prompt]],
    ]
    if let schema {
      body["output_config"] = ["format": ["type": "json_schema", "schema": schema]]
    }

    var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 120
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
    request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await URLSession.shared.data(for: request)

    guard let http = response as? HTTPURLResponse else {
      throw InsightServiceError(message: "No response from Claude.")
    }
    guard (200..<300).contains(http.statusCode) else {
      let detail = errorMessage(from: data) ?? "HTTP \(http.statusCode)"
      logger.error("HTTP \(http.statusCode, privacy: .public) — \(detail, privacy: .public)")
      throw InsightServiceError(message: "Claude request failed: \(detail)")
    }

    return data
  }

  /// Pulls the JSON text block out of a Claude response, applying `decode` to it.
  private static func decodeTextBlock<T>(from data: Data, _ decode: (Data) throws -> T) throws -> T {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw InsightServiceError(message: "Unexpected response from Claude.")
    }

    if object["stop_reason"] as? String == "refusal" {
      throw InsightServiceError(message: "Claude declined this request.")
    }

    guard let content = object["content"] as? [[String: Any]] else {
      throw InsightServiceError(message: "Empty response from Claude.")
    }

    for block in content where block["type"] as? String == "text" {
      guard let text = block["text"] as? String, let textData = text.data(using: .utf8) else {
        continue
      }
      return try decode(textData)
    }

    throw InsightServiceError(message: "No text in Claude response.")
  }

  private static func synthesis(from data: Data) throws -> SessionSynthesis {
    try decodeTextBlock(from: data) { textData in
      let decoded = try JSONDecoder().decode(PatternsDTO.self, from: textData)
      let title = decoded.title?.trimmingCharacters(in: .whitespacesAndNewlines)
      return SessionSynthesis(
        title: (title?.isEmpty == false) ? title : nil,
        patterns: decoded.patterns.map { InsightPill(kind: .pattern, text: $0.text) }
      )
    }
  }

  private static func insights(from data: Data) throws -> [InsightPill] {
    try decodeTextBlock(from: data) { textData in
      try JSONDecoder().decode(InsightsDTO.self, from: textData).insights
    }
  }

  private static func errorMessage(from data: Data) -> String? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let error = object["error"] as? [String: Any],
          let message = error["message"] as? String else {
      return nil
    }
    return message
  }
}

/// Result of the end-of-session synthesis: a short session title (for naming a
/// saved recording) plus the wider-pattern pills.
struct SessionSynthesis {
  let title: String?
  let patterns: [InsightPill]
}

private struct InsightsDTO: Decodable {
  let insights: [InsightPill]
}

private struct PatternsDTO: Decodable {
  struct Pattern: Decodable { let text: String }
  let title: String?
  let patterns: [Pattern]
}
