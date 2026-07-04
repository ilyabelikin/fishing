import Foundation
import Observation

/// A single captured pill preserved with a saved recording, so opening it can
/// replay exactly what was on screen — ambient readings and insights alike.
enum SavedEntry: Codable, Equatable {
  case ambient(label: String, symbol: String)
  case insight(kind: String, text: String)
}

/// One saved recording in the history: a short title (from the synthesis pass),
/// the date it was captured, and the pills captured during it. Shown as a
/// neutral summary pill at the top of the tray once its session is saved.
struct SavedSession: Identifiable, Codable, Equatable {
  let id: UUID
  let title: String
  let date: Date
  let entries: [SavedEntry]

  init(title: String, date: Date, entries: [SavedEntry]) {
    id = UUID()
    self.title = title
    self.date = date
    self.entries = entries
  }

  private enum CodingKeys: String, CodingKey { case id, title, date, entries }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    title = try c.decode(String.self, forKey: .title)
    date = try c.decode(Date.self, forKey: .date)
    // Older saves (before detail view) have no entries — default to empty.
    entries = try c.decodeIfPresent([SavedEntry].self, forKey: .entries) ?? []
  }

  private static let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "d MMM yyyy"
    return f
  }()

  /// e.g. "21 Jan 2026".
  var displayDate: String { Self.dateFormatter.string(from: date) }
}

/// Persists the recording history across launches (JSON in `UserDefaults`),
/// newest first.
@Observable
@MainActor
final class SessionStore {
  private(set) var sessions: [SavedSession] = []

  private let defaultsKey = "savedSessions"

  init() { load() }

  func add(_ session: SavedSession) {
    sessions.insert(session, at: 0)
    persist()
  }

  func delete(_ id: UUID) {
    sessions.removeAll { $0.id == id }
    persist()
  }

  private func load() {
    guard let data = UserDefaults.standard.data(forKey: defaultsKey),
          let decoded = try? JSONDecoder().decode([SavedSession].self, from: data) else {
      return
    }
    sessions = decoded
  }

  private func persist() {
    guard let data = try? JSONEncoder().encode(sessions) else { return }
    UserDefaults.standard.set(data, forKey: defaultsKey)
  }
}
