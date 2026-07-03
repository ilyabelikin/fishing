import Foundation
import Observation

/// Which language model turns a session's transcript into insights.
///
/// Defaults to Apple's on-device model — free, private, no key, nothing leaves
/// the device. The Claude option routes the same analysis to Anthropic's API
/// for stronger results, at the cost of sending the derived transcript text off
/// device (and needing your own API key).
enum LLMEngine: String, CaseIterable, Identifiable {
  case onDevice
  case claude

  var id: String { rawValue }

  /// Full name for pickers and Settings.
  var displayName: String {
    switch self {
    case .onDevice: return "On-device"
    case .claude: return "Claude Sonnet 5"
    }
  }

  /// Compact name for the inline selector at the bottom of the main screen.
  var shortLabel: String {
    switch self {
    case .onDevice: return "On-device"
    case .claude: return "Claude"
    }
  }

  var symbolName: String {
    switch self {
    case .onDevice: return "cpu"
    case .claude: return "cloud"
    }
  }
}

/// A plain, `Sendable` snapshot of the current engine choice and credentials,
/// safe to read from the nonisolated inference code paths.
struct EngineConfig {
  var engine: LLMEngine
  var apiKey: String?
  var cloudModel: String
}

/// The single source of truth for the engine choice (in `UserDefaults`) and the
/// API key (in the Keychain). Readable from any isolation context so the
/// inference statics don't have to hop to the main actor.
enum EngineStore {
  static let cloudModel = "claude-sonnet-5"

  private static let engineDefaultsKey = "selectedLLMEngine"

  static func selectedEngine() -> LLMEngine {
    let raw = UserDefaults.standard.string(forKey: engineDefaultsKey) ?? ""
    return LLMEngine(rawValue: raw) ?? .onDevice
  }

  static func setSelectedEngine(_ engine: LLMEngine) {
    UserDefaults.standard.set(engine.rawValue, forKey: engineDefaultsKey)
  }

  static func config() -> EngineConfig {
    EngineConfig(engine: selectedEngine(), apiKey: Keychain.readAPIKey(), cloudModel: cloudModel)
  }
}

/// Observable, main-actor view model mirroring `EngineStore` for SwiftUI. The
/// picker binds to `engine`; the key field calls `saveAPIKey`/`clearAPIKey`.
@Observable
@MainActor
final class EngineSettings {
  var engine: LLMEngine {
    didSet { EngineStore.setSelectedEngine(engine) }
  }

  private(set) var hasAPIKey: Bool

  init() {
    engine = EngineStore.selectedEngine()
    hasAPIKey = Keychain.readAPIKey() != nil
  }

  func saveAPIKey(_ key: String) {
    Keychain.saveAPIKey(key)
    hasAPIKey = Keychain.readAPIKey() != nil
  }

  func clearAPIKey() {
    Keychain.deleteAPIKey()
    hasAPIKey = false
    // Don't leave the app pointed at a cloud engine it can no longer reach.
    if engine == .claude {
      engine = .onDevice
    }
  }
}
