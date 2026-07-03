import AVFoundation
import SoundAnalysis
import os

/// Wraps `SNAudioStreamAnalyzer` to classify ambient sound in real time
/// (music, speech, birds, traffic, etc.) from the same buffers the speech
/// transcriber consumes. Not actor-isolated — `process(buffer:at:)` is called
/// directly from the audio tap's real-time callback, matching how the tap
/// talks to the transcription pipeline.
final class SoundEventClassifier: NSObject, SNResultsObserving, @unchecked Sendable {
  private static let logger = Logger(subsystem: "app.fishingforinsights", category: "SoundEventClassifier")

  /// Only surface a classification above this confidence, so faint/ambiguous
  /// readings don't spam the pill tray.
  private let confidenceThreshold: Double = 0.45

  private let queue = DispatchQueue(label: "app.fishingforinsights.soundanalysis")
  private var analyzer: SNAudioStreamAnalyzer?

  /// Called on an arbitrary background queue whenever a new sound event
  /// crosses the confidence threshold. Callers should hop to the main actor
  /// before touching UI state.
  var onEvent: (@Sendable (String, Double) -> Void)?

  func start(format: AVAudioFormat) throws {
    let analyzer = SNAudioStreamAnalyzer(format: format)
    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    try analyzer.add(request, withObserver: self)
    queue.sync {
      self.analyzer = analyzer
    }
  }

  func process(buffer: AVAudioPCMBuffer, at framePosition: AVAudioFramePosition) {
    queue.async { [weak self] in
      self?.analyzer?.analyze(buffer, atAudioFramePosition: framePosition)
    }
  }

  func stop() {
    queue.sync {
      analyzer?.removeAllRequests()
      analyzer = nil
    }
  }

  func request(_ request: SNRequest, didProduce result: SNResult) {
    guard let result = result as? SNClassificationResult,
          let top = result.classifications.first,
          top.confidence >= confidenceThreshold
    else {
      return
    }

    onEvent?(top.identifier, top.confidence)
  }

  func request(_ request: SNRequest, didFailWithError error: Error) {
    Self.logger.error("Sound classification failed: \(error.localizedDescription, privacy: .public)")
  }

  func requestDidComplete(_ request: SNRequest) {}
}

/// Maps SoundAnalysis's taxonomy identifiers to short, human-readable pill
/// labels. Falls back to a prettified version of the raw identifier for
/// anything not explicitly curated, so unmapped categories still read fine.
enum SoundLabel {
  private static let symbols: [String: String] = [
    "People Talking": "person.wave.2.fill",
    "Music Is Playing": "music.note",
    "Someone Is Singing": "music.mic",
    "Birds Singing": "bird.fill",
    "Vehicle Passing": "car.fill",
    "Bus Passing": "bus.fill",
    "Traffic Noise": "car.2.fill",
    "Door Sound": "door.left.hand.closed",
    "Knocking": "hand.knock.fill",
    "Laughter": "face.smiling.fill",
    "Quiet": "moon.zzz.fill",
    "Windy": "wind",
    "Typing": "keyboard.fill",
    "Dog Barking": "dog.fill",
    "Water Sound": "drop.fill",
    "Rain": "cloud.rain.fill",
  ]

  private static let labelMap: [String: String] = [
    "speech": "People Talking",
    "male_speech_and_man_speaking": "People Talking",
    "female_speech_and_woman_speaking": "People Talking",
    "conversation": "People Talking",
    "child_speech_and_kid_speaking": "People Talking",
    "music": "Music Is Playing",
    "musical_instrument": "Music Is Playing",
    "singing": "Someone Is Singing",
    "bird_vocalization_and_bird_call_and_bird_song": "Birds Singing",
    "bird": "Birds Singing",
    "vehicle": "Vehicle Passing",
    "car": "Vehicle Passing",
    "car_passing_by": "Vehicle Passing",
    "bus": "Bus Passing",
    "traffic_noise_and_roadway_noise": "Traffic Noise",
    "door": "Door Sound",
    "knock": "Knocking",
    "laughter": "Laughter",
    "silence": "Quiet",
    "wind_noise_and_microphone_wind_noise": "Windy",
    "typing": "Typing",
    "dog_bark": "Dog Barking",
    "water": "Water Sound",
    "rain": "Rain",
  ]

  static func friendly(for identifier: String) -> String {
    labelMap[identifier] ?? prettified(identifier)
  }

  static func symbolName(for label: String) -> String {
    symbols[label] ?? "waveform"
  }

  private static func prettified(_ identifier: String) -> String {
    identifier
      .replacingOccurrences(of: "_and_", with: " ")
      .replacingOccurrences(of: "_", with: " ")
      .capitalized
  }
}
