import AVFoundation
import CoreMedia
import Foundation
import Speech
import os

private let speechLogger = Logger(subsystem: "app.fishingforinsights", category: "Speech")

/// Runs on-device speech transcription for the life of a listening session,
/// accumulating a flat transcript. Adapted from join.the.dots's
/// `JournalRecorder` — same `SpeechAnalyzer`/`SpeechTranscriber` pipeline, but
/// without the segment-reordering/editing machinery a journaling UI needs;
/// this just needs one growing transcript to hand to Claude at the end.
@Observable
@MainActor
final class SpeechCapture {
  private(set) var transcript = ""

  private var analyzer: SpeechAnalyzer?
  private var transcriber: SpeechTranscriber?
  private var resultTask: Task<Void, Never>?
  private var analysisTask: Task<Void, Never>?

  /// Non-isolated ingestion pipeline the audio tap feeds directly, so every
  /// buffer doesn't have to hop to the main actor.
  private(set) var converter: AudioFormatConverter?
  private(set) var bridge: AnalyzerStreamBridge?

  /// Prepares the transcriber and analyzer for `inputFormat` and starts
  /// consuming results. Throws if on-device speech isn't available or the
  /// locale model can't be installed.
  func start(inputFormat: AVAudioFormat) async throws {
    guard SpeechTranscriber.isAvailable else {
      throw SpeechCaptureError.unavailable
    }

    transcript = ""

    let locale = await supportedLocale()
    let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
    try await ensureModel(for: transcriber, locale: locale)

    guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
      throw SpeechCaptureError.unsupportedAudioFormat
    }
    guard let converter = AudioFormatConverter(from: inputFormat, to: analyzerFormat) else {
      throw SpeechCaptureError.unsupportedAudioFormat
    }

    let bridge = AnalyzerStreamBridge()
    let stream = AsyncStream<AnalyzerInput> { continuation in
      bridge.continuation = continuation
    }

    let analyzer = SpeechAnalyzer(
      modules: [transcriber],
      options: .init(priority: .userInitiated, modelRetention: .lingering)
    )

    self.transcriber = transcriber
    self.analyzer = analyzer
    self.converter = converter
    self.bridge = bridge

    speechLogger.notice("SpeechCapture starting — locale \(locale.identifier(.bcp47), privacy: .public)")

    resultTask = Task { [weak self] in
      guard let self else { return }
      do {
        for try await result in transcriber.results {
          await self.consume(result)
        }
      } catch is CancellationError {
      } catch {
        speechLogger.error("Transcriber stream failed: \(error.localizedDescription, privacy: .public)")
      }
    }

    analysisTask = Task { [weak self] in
      guard let self else { return }
      do {
        try await analyzer.prepareToAnalyze(in: analyzerFormat)
        try await analyzer.start(inputSequence: stream)
      } catch is CancellationError {
      } catch {
        speechLogger.error("Analyzer failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Ends the input stream, waits for any trailing results to finalize, then
  /// tears everything down.
  func stop() async {
    bridge?.continuation?.finish()
    try? await analyzer?.finalizeAndFinishThroughEndOfInput()

    resultTask?.cancel()
    analysisTask?.cancel()
    resultTask = nil
    analysisTask = nil
    analyzer = nil
    transcriber = nil
    converter = nil
    bridge = nil
  }

  private func consume(_ result: SpeechTranscriber.Result) {
    guard result.isFinal else { return }

    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }

    transcript = transcript.isEmpty ? text : "\(transcript) \(text)"
  }

  private func supportedLocale() async -> Locale {
    if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .autoupdatingCurrent) {
      return locale
    }

    let installed = await SpeechTranscriber.installedLocales
    if let locale = installed.first {
      return locale
    }

    let supported = await SpeechTranscriber.supportedLocales
    return supported.first ?? Locale(identifier: "en_US")
  }

  private func ensureModel(for transcriber: SpeechTranscriber, locale: Locale) async throws {
    let targetID = locale.identifier(.bcp47)

    let supported = await SpeechTranscriber.supportedLocales
    guard supported.contains(where: { $0.identifier(.bcp47) == targetID }) else {
      throw SpeechCaptureError.localeNotSupported
    }

    let reserved = await AssetInventory.reservedLocales
    if !reserved.contains(where: { $0.identifier(.bcp47) == targetID }) {
      _ = try await AssetInventory.reserve(locale: locale)
    }

    if await AssetInventory.status(forModules: [transcriber]) != .installed {
      if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
        try await request.downloadAndInstall()
      }
    }
  }
}

enum SpeechCaptureError: LocalizedError {
  case unavailable
  case unsupportedAudioFormat
  case localeNotSupported

  var errorDescription: String? {
    switch self {
    case .unavailable:
      return "On-device speech isn't available on this device."
    case .unsupportedAudioFormat:
      return "This device can't provide an audio format the transcriber supports."
    case .localeNotSupported:
      return "On-device speech isn't available for your language yet."
    }
  }
}

/// A `Sendable` box around the analyzer's input continuation so the audio
/// tap's real-time callback can yield into it without actor hops.
final class AnalyzerStreamBridge: @unchecked Sendable {
  var continuation: AsyncStream<AnalyzerInput>.Continuation?
}

/// Converts real-time microphone buffers into the sample format
/// `SpeechAnalyzer` requires, resampling as needed. `@unchecked Sendable` so
/// it can be used inside the non-isolated audio tap callback.
final class AudioFormatConverter: @unchecked Sendable {
  private let converter: AVAudioConverter
  private let outputFormat: AVAudioFormat

  init?(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) {
    guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
      return nil
    }

    self.converter = converter
    self.outputFormat = outputFormat
  }

  func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    let ratio = outputFormat.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1_024

    guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
      return nil
    }

    var providedInput = false
    var conversionError: NSError?
    let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
      if providedInput {
        inputStatus.pointee = .noDataNow
        return nil
      }

      providedInput = true
      inputStatus.pointee = .haveData
      return buffer
    }

    guard status != .error, conversionError == nil, output.frameLength > 0 else {
      return nil
    }

    return output
  }
}
