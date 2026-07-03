import Foundation

/// A live "what's happening around me" reading, surfaced while a session is
/// recording. Sourced from on-device sound classification.
struct LivePill: Identifiable, Equatable {
  let id: UUID
  let label: String
  let symbolName: String
  /// Increments each time this same sound recurs within the current ambient
  /// run, so the pill can pulse in place instead of a duplicate being added.
  var bumpCount: Int = 0

  init(label: String, symbolName: String) {
    id = UUID()
    self.label = label
    self.symbolName = symbolName
  }
}

/// One entry in the session's chronological tray. Ambient sound readings and
/// Claude insights share a single ordered feed so they interleave in the order
/// they actually surfaced, rather than sound pills all clustering at the top.
enum FeedEntry: Identifiable, Equatable {
  case ambient(LivePill)
  case insight(InsightPill)

  var id: UUID {
    switch self {
    case .ambient(let pill): return pill.id
    case .insight(let pill): return pill.id
    }
  }
}

/// A post-session insight extracted from the transcript by Claude — a topic,
/// a notable point, or an emotional-tone read.
struct InsightPill: Identifiable, Decodable, Equatable {
  enum Kind: String, Decodable {
    /// Something notable noticed in the conversation — a fact, decision, or
    /// dynamic — as a short declarative phrase.
    case observation
    /// A concrete, actionable suggestion or next step implied by the talk.
    case suggestion
    /// An interesting line quoted verbatim from the transcript.
    case quote
    /// One read on the emotional tone.
    case emotion
    /// A cross-cutting theme derived at the end of a session from all the
    /// batch insights — the "wider pattern" pass, not a per-batch reading.
    case pattern
  }

  let id = UUID()
  let kind: Kind
  let text: String

  private enum CodingKeys: String, CodingKey {
    case kind, text
  }
}
