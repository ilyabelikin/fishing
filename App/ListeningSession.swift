import AVFoundation
import Observation
import Speech
import SwiftUI
import os

private let sessionLogger = Logger(subsystem: "app.fishingforinsights", category: "ListeningSession")

/// Orchestrates one fishing session: a persistent, background-capable
/// `AVAudioEngine` feeds two parallel consumers off the same tap — live sound
/// classification (for the "reality awareness" pills) and continuous speech
/// transcription (for the post-session Claude insight pass).
@Observable
@MainActor
final class ListeningSession {
  enum Phase: Equatable {
    case idle
    case listening
    case analyzing
    case showingInsights
  }

  private(set) var phase: Phase = .idle
  /// The single chronological tray of everything surfaced this session —
  /// ambient sound readings and Claude insights, interleaved in arrival order.
  private(set) var feed: [FeedEntry] = []
  private(set) var errorMessage: String?

  /// True once at least one Claude insight has landed — drives status copy.
  var hasInsights: Bool {
    feed.contains { if case .insight = $0 { true } else { false } }
  }

  /// The insight pills currently in the feed, in order.
  private var currentInsights: [InsightPill] {
    feed.compactMap { if case .insight(let pill) = $0 { pill } else { nil } }
  }

  /// The most recent distinct ambient readings, for the "what was around you"
  /// context handed to Claude.
  private var recentAmbientLabels: [String] {
    var seen = Set<String>()
    var labels: [String] = []
    for case .ambient(let pill) in feed.reversed() where seen.insert(pill.label).inserted {
      labels.append(pill.label)
      if labels.count == 8 { break }
    }
    return labels.reversed()
  }

  /// How often, while listening, we check whether enough new speech has
  /// accumulated to fire another background insight batch.
  private let batchInterval: Duration = .seconds(20)
  /// A batch only fires once its unsent slice has at least this many words, so
  /// we don't spend a request on a stray phrase.
  private let minBatchWords = 25

  private let soundClassifier = SoundEventClassifier()
  private let speechCapture = SpeechCapture()

  private var engine: AVAudioEngine?

  /// Characters of `speechCapture.transcript` already sent for analysis — the
  /// cursor that splits the finalized transcript into not-yet-analyzed slices.
  private var dispatchedCount = 0
  /// In-flight background batch analyses, awaited before the synthesis pass.
  private var batchTasks: [Task<Void, Never>] = []
  /// The periodic loop that fires batches while listening.
  private var batchPoller: Task<Void, Never>?

  /// Persisted history of saved recordings, shown as summary pills at the top.
  private let store = SessionStore()
  var savedSessions: [SavedSession] { store.sessions }

  /// The title produced by the synthesis pass, held until the session is saved.
  private var pendingTitle: String?

  /// A saved recording the user opened for a read-only detail view (title,
  /// captured pills, Close/Delete). Nil during normal live use.
  private(set) var viewingSession: SavedSession?

  /// Whether the just-finished session has anything worth saving.
  var hasSessionData: Bool { !feed.isEmpty }

  func toggle() {
    switch phase {
    case .idle, .showingInsights:
      Task { await start() }
    case .listening:
      Task { await stop() }
    case .analyzing:
      break
    }
  }

  private func start() async {
    errorMessage = nil

    // Starting a new recording over unsaved results banks them first — the
    // finished session collapses into a saved history pill rather than vanishing.
    if phase == .showingInsights, hasSessionData {
      save()
    }

    guard await ensurePermissions() else {
      return
    }

    do {
      try configureBackgroundAudioSession()

      let engine = AVAudioEngine()
      let inputNode = engine.inputNode
      let inputFormat = inputNode.outputFormat(forBus: 0)

      try soundClassifier.start(format: inputFormat)
      soundClassifier.onEvent = { [weak self] identifier, _ in
        Task { @MainActor in
          self?.addLivePill(for: identifier)
        }
      }

      try await speechCapture.start(inputFormat: inputFormat)

      guard let converter = speechCapture.converter, let bridge = speechCapture.bridge else {
        throw SpeechCaptureError.unsupportedAudioFormat
      }

      let classifier = soundClassifier
      let frameCounter = FrameCounter()

      inputNode.installTap(onBus: 0, bufferSize: 4_096, format: inputFormat) { buffer, _ in
        let position = frameCounter.advance(by: buffer.frameLength)
        classifier.process(buffer: buffer, at: position)

        if let converted = converter.convert(buffer) {
          bridge.continuation?.yield(AnalyzerInput(buffer: converted))
        }
      }

      try engine.start()

      self.engine = engine
      feed = []
      dispatchedCount = 0
      batchTasks = []
      phase = .listening
      startBatchPoller()
    } catch {
      sessionLogger.error("Failed to start listening: \(error.localizedDescription, privacy: .public)")
      errorMessage = error.localizedDescription
      tearDown()
    }
  }

  private func stop() async {
    guard phase == .listening else { return }

    phase = .analyzing
    batchPoller?.cancel()
    batchPoller = nil
    tearDown()

    // Drain the final transcript (which finalizes trailing speech), then flush
    // whatever slice remains unsent as one last batch.
    await speechCapture.stop()
    dispatchReadyBatch(force: true)

    // Wait for every batch — the final one and any still in flight — so the
    // synthesis pass sees the complete set of insights.
    for task in batchTasks {
      await task.value
    }
    batchTasks = []

    // Wider-pattern + title pass over everything the batches surfaced. Runs
    // whenever there's at least one insight so even a short session gets a name.
    var title: String?
    if !currentInsights.isEmpty {
      let events = recentAmbientLabels
      let snapshot = currentInsights
      do {
        let synth = try await InsightService.synthesize(insights: snapshot, ambientEvents: events)
        appendInsights(synth.patterns)
        title = synth.title
      } catch {
        sessionLogger.error("Synthesis failed: \(error.localizedDescription, privacy: .public)")
      }
    }
    pendingTitle = title ?? fallbackTitle()

    phase = .showingInsights
  }

  /// Banks the finished session as a saved history pill and clears the tray.
  func save() {
    guard hasSessionData else {
      discard()
      return
    }
    let title = pendingTitle ?? fallbackTitle()
    let entries: [SavedEntry] = feed.map { entry in
      switch entry {
      case .ambient(let pill): return .ambient(label: pill.label, symbol: pill.symbolName)
      case .insight(let pill): return .insight(kind: pill.kind.rawValue, text: pill.text)
      }
    }
    store.add(SavedSession(title: title, date: Date(), entries: entries))
    pendingTitle = nil
    withAnimation(.smooth(duration: 0.4)) {
      feed.removeAll()
    }
    dispatchedCount = 0
    phase = .idle
  }

  /// Opens a saved recording for read-only viewing. Ignored mid-recording so a
  /// live session isn't hidden behind the detail view.
  func openSaved(_ session: SavedSession) {
    guard phase == .idle || phase == .showingInsights else { return }
    viewingSession = session
  }

  func closeSaved() {
    viewingSession = nil
  }

  /// Throws the finished session away without saving.
  func discard() {
    pendingTitle = nil
    withAnimation(.smooth(duration: 0.35)) {
      feed.removeAll()
    }
    dispatchedCount = 0
    phase = .idle
  }

  func deleteSaved(_ id: UUID) {
    if viewingSession?.id == id {
      viewingSession = nil
    }
    store.delete(id)
  }

  /// A title for sessions the synthesis pass couldn't name (too few insights,
  /// engine error, or speech-free ambient-only sessions).
  private func fallbackTitle() -> String {
    if let observation = currentInsights.first(where: { $0.kind == .observation })?.text {
      return observation
    }
    if let any = currentInsights.first?.text {
      return any
    }
    if let sound = recentAmbientLabels.last {
      return "\(sound) session"
    }
    return "Session"
  }

  /// Runs while listening: every `batchInterval`, fire an insight batch if
  /// enough new speech has piled up.
  private func startBatchPoller() {
    batchPoller = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: self?.batchInterval ?? .seconds(20))
        guard let self, !Task.isCancelled, self.phase == .listening else { continue }
        self.dispatchReadyBatch(force: false)
      }
    }
  }

  /// Sends the not-yet-analyzed slice of the transcript to Claude in the
  /// background and streams the resulting pills into the tray. `force` sends
  /// whatever remains (used at stop); otherwise it waits for `minBatchWords`.
  private func dispatchReadyBatch(force: Bool) {
    let full = speechCapture.transcript
    guard full.count > dispatchedCount else { return }

    let slice = String(full.dropFirst(dispatchedCount)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !slice.isEmpty else { return }

    let wordCount = slice.split(whereSeparator: \.isWhitespace).count
    guard force || wordCount >= minBatchWords else { return }

    dispatchedCount = full.count

    let events = recentAmbientLabels
    let task = Task { [weak self] in
      do {
        let pills = try await InsightService.analyze(transcript: slice, ambientEvents: events)
        self?.appendInsights(pills)
      } catch {
        sessionLogger.error("Batch analysis failed: \(error.localizedDescription, privacy: .public)")
        self?.errorMessage = error.localizedDescription
      }
    }
    batchTasks.append(task)
  }

  /// Appends batch/synthesis pills to the feed, skipping ones whose text
  /// already appears so a topic recurring across batches doesn't stack up.
  private func appendInsights(_ pills: [InsightPill]) {
    let existing = Set(currentInsights.map { $0.text.lowercased() })
    let fresh = pills.filter { !existing.contains($0.text.lowercased()) }
    guard !fresh.isEmpty else { return }

    withAnimation {
      feed.append(contentsOf: fresh.map(FeedEntry.insight))
    }
  }

  private func addLivePill(for identifier: String) {
    let label = SoundLabel.friendly(for: identifier)

    // Merge within the current ambient run: if this sound is already showing
    // among the trailing gray pills (since the last insight), pulse it in place
    // instead of adding a duplicate. An insight ends the run, so the same sound
    // afterward starts a fresh pill.
    var index = feed.count - 1
    while index >= 0 {
      switch feed[index] {
      case .insight:
        index = -1
      case .ambient(let pill):
        if pill.label == label {
          var bumped = pill
          bumped.bumpCount += 1
          feed[index] = .ambient(bumped)
          return
        }
        index -= 1
      }
    }

    let pill = LivePill(label: label, symbolName: SoundLabel.symbolName(for: label))
    withAnimation {
      feed.append(.ambient(pill))
    }
  }

  private func tearDown() {
    engine?.inputNode.removeTap(onBus: 0)
    engine?.stop()
    engine = nil

    soundClassifier.stop()

    deactivateAudioSession()
  }

  private func ensurePermissions() async -> Bool {
    let microphoneAllowed = await withCheckedContinuation { continuation in
      AVAudioApplication.requestRecordPermission { granted in
        continuation.resume(returning: granted)
      }
    }

    guard microphoneAllowed else {
      errorMessage = "Microphone access is required."
      return false
    }

    let speechStatus = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { status in
        continuation.resume(returning: status)
      }
    }

    guard speechStatus == .authorized else {
      errorMessage = "Speech recognition access was denied."
      return false
    }

    return true
  }

  private func configureBackgroundAudioSession() throws {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .allowBluetooth])
    try session.setActive(true, options: .notifyOthersOnDeactivation)
    #endif
  }

  private func deactivateAudioSession() {
    #if os(iOS)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #endif
  }
}

/// A plain, lock-protected frame counter the audio tap's real-time callback
/// can advance synchronously without hopping to the main actor.
private final class FrameCounter: @unchecked Sendable {
  private var position: AVAudioFramePosition = 0
  private let lock = NSLock()

  func advance(by frames: AVAudioFrameCount) -> AVAudioFramePosition {
    lock.lock()
    defer { lock.unlock() }
    let current = position
    position += AVAudioFramePosition(frames)
    return current
  }
}
