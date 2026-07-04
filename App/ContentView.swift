import SwiftUI

struct ContentView: View {
  @State var session: ListeningSession
  @State private var showingSettings = false
  @State private var pulse = false
  @State private var hoveringDot = false
  @State private var dotPressed = false
  @State private var engine = EngineSettings()

  private var isListening: Bool { session.phase == .listening }
  private var isAnalyzing: Bool { session.phase == .analyzing }

  var body: some View {
    ZStack {
      AmbientGlow(isActive: isListening)
        .ignoresSafeArea()

      // The history sits on top and runs up past the top edge; only the last
      // two rest in view. The live zone below is a full viewport tall, which
      // creates the upward overflow so older records can hide above and be
      // reached by scrolling up. Starting a session scrolls that zone into view.
      GeometryReader { geo in
        ScrollViewReader { proxy in
          ScrollView {
            cardsArea(liveZoneHeight: geo.size.height)
              .frame(maxWidth: .infinity)
              .padding(.horizontal, 24)
              .padding(.top, 24)
              .padding(.bottom, 280)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .scrollBounceBehavior(.basedOnSize)
          .mask(
            LinearGradient(
              stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.05),
                .init(color: .black, location: 1),
              ],
              startPoint: .top,
              endPoint: .bottom
            )
          )
          .onChange(of: session.phase) { _, _ in positionScroll(proxy, animated: true) }
          .onChange(of: session.savedSessions.count) { _, _ in positionScroll(proxy, animated: false) }
          .onAppear { positionScroll(proxy, animated: false) }
        }
      }

      // Frosted shelf pinned to the bottom: a thin material that fades in from
      // transparent up top to soft frost below, so cards scrolling into it blur
      // and dissolve under the control instead of hitting a hard cutoff.
      VStack(spacing: 12) {
        if session.viewingSession != nil {
          closeDeleteRow
        } else {
          if session.phase == .showingInsights {
            saveDiscardRow
          }
          bigButton
          statusLine
          engineSelector
        }
      }
      .padding(.horizontal, 24)
      .padding(.top, 40)
      .padding(.bottom, 24)
      .frame(maxWidth: .infinity)
      .animation(.smooth(duration: 0.3), value: session.phase)
      .animation(.smooth(duration: 0.3), value: session.viewingSession)
      .background(
        Rectangle()
          .fill(.ultraThinMaterial)
          .mask(
            LinearGradient(
              stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.6), location: 0.35),
                .init(color: .black, location: 0.7),
              ],
              startPoint: .top,
              endPoint: .bottom
            )
          )
          .ignoresSafeArea(edges: .bottom)
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          showingSettings = true
        } label: {
          Image(systemName: "gearshape.fill")
        }
      }
    }
    .sheet(isPresented: $showingSettings) {
      SettingsView(settings: engine)
    }
  }

  /// A small gray control at the bottom showing which engine is generating
  /// insights — tap to switch between on-device and Claude without opening
  /// Settings.
  private var engineSelector: some View {
    Menu {
      Picker("Engine", selection: $engine.engine) {
        ForEach(LLMEngine.allCases) { option in
          Label(option.displayName, systemImage: option.symbolName).tag(option)
        }
      }
      Divider()
      Button("Engine settings…") { showingSettings = true }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: engine.engine.symbolName)
        Text(engine.engine.shortLabel)
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 8, weight: .semibold))
      }
      .font(.caption)
      .foregroundStyle(.tertiary)
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
  }

  /// The id of the record that should rest at the top of the viewport when
  /// idle — the second-newest, so the newest two show and older run up above.
  private var historyWindowTopID: UUID? {
    let saved = session.savedSessions // newest first
    if saved.count >= 2 { return saved[1].id }
    return saved.last?.id
  }

  /// Rests the scroll: idle → the newest two records on top (older above the
  /// fold); during/after a session → the live zone in view.
  private func positionScroll(_ proxy: ScrollViewProxy, animated: Bool) {
    guard session.viewingSession == nil else { return }
    let move = {
      switch session.phase {
      case .idle:
        if let id = historyWindowTopID { proxy.scrollTo(id, anchor: .top) }
      default:
        proxy.scrollTo("liveTop", anchor: .top)
      }
    }
    if animated {
      withAnimation(.smooth(duration: 0.5), move)
    } else {
      move()
    }
  }

  private func cardsArea(liveZoneHeight: CGFloat) -> some View {
    Group {
      if let viewing = session.viewingSession {
        detailCards(for: viewing)
      } else {
        liveCards(liveZoneHeight: liveZoneHeight)
      }
    }
    .frame(minHeight: 44)
    .animation(.smooth(duration: 0.35), value: session.feed.map(\.id))
    .animation(.smooth(duration: 0.3), value: session.viewingSession)
  }

  /// History on top (oldest up top, newest just above the tray) then the live
  /// zone — a full-viewport-tall region so older records overflow above and the
  /// current session gets a full screen of room below.
  private func liveCards(liveZoneHeight: CGFloat) -> some View {
    VStack(spacing: 8) {
      ForEach(Array(session.savedSessions.reversed())) { item in
        SavedSessionPill(
          session: item,
          onOpen: { session.openSaved(item) },
          onDelete: { session.deleteSaved(item.id) }
        )
        .id(item.id)
      }

      Color.clear.frame(height: 0).id("liveTop")

      GlassEffectContainer {
        FlowLayout(spacing: 8) {
          ForEach(session.feed) { entry in
            switch entry {
            case .ambient(let pill):
              GlassPill(symbolName: pill.symbolName, text: pill.label, bump: pill.bumpCount)
            case .insight(let pill):
              insightPillView(kind: pill.kind, text: pill.text)
            }
          }
        }
      }
      .frame(minHeight: liveZoneHeight, alignment: .top)
    }
    .animation(.smooth(duration: 0.4), value: session.savedSessions.map(\.id))
  }

  /// A read-only replay of one saved recording: its title header plus every
  /// pill captured during it.
  private func detailCards(for saved: SavedSession) -> some View {
    VStack(spacing: 8) {
      SavedSessionPill(
        session: saved,
        onDelete: { session.deleteSaved(saved.id) },
        showsChevron: false
      )

      GlassEffectContainer {
        FlowLayout(spacing: 8) {
          ForEach(Array(saved.entries.enumerated()), id: \.offset) { _, entry in
            switch entry {
            case .ambient(let label, let symbol):
              GlassPill(symbolName: symbol, text: label)
            case .insight(let kind, let text):
              insightPillView(kind: InsightPill.Kind(rawValue: kind) ?? .observation, text: text)
            }
          }
        }
      }
    }
  }

  /// A single insight pill, reconstructing the kind's icon (incl. the
  /// text-derived emotion icon) and quote styling from kind + text alone.
  private func insightPillView(kind: InsightPill.Kind, text: String) -> some View {
    let pill = InsightPill(kind: kind, text: text)
    return GlassPill(
      symbolName: pill.symbolName,
      text: pill.text,
      tint: kind.tint,
      quoted: kind == .quote
    )
  }

  /// The big dot's outer glass tint — the same hue, but noticeably stronger on
  /// hover so pointing at it clearly lights it up before a click.
  private var outerTint: Color {
    let base: Color = isListening ? .red : .accentColor
    let opacity = hoveringDot ? (isListening ? 0.5 : 0.42) : (isListening ? 0.3 : 0.22)
    return base.opacity(opacity)
  }

  /// Shown after a session finishes: keep it (collapses into a saved history
  /// pill) or throw it away. Starting a new recording also saves automatically.
  private var saveDiscardRow: some View {
    HStack(spacing: 12) {
      Button(role: .cancel) {
        session.discard()
      } label: {
        Label("Discard", systemImage: "trash")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)

      Button {
        session.save()
      } label: {
        Label("Save", systemImage: "checkmark")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
    }
    .controlSize(.large)
    .transition(.opacity.combined(with: .move(edge: .bottom)))
  }

  /// Shown while viewing a saved recording: close the detail, or delete the
  /// recording. Mirrors the Save/Discard row's placement and style.
  private var closeDeleteRow: some View {
    HStack(spacing: 12) {
      Button(role: .destructive) {
        if let viewing = session.viewingSession {
          session.deleteSaved(viewing.id)
        }
      } label: {
        Label("Delete", systemImage: "trash")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)
      .tint(.red)

      Button {
        session.closeSaved()
      } label: {
        Label("Close", systemImage: "xmark")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
    }
    .controlSize(.large)
    .transition(.opacity.combined(with: .move(edge: .bottom)))
  }

  private var bigButton: some View {
    GlassEffectContainer {
      ZStack {
        Circle()
          .fill(.clear)
          .glassEffect(
            .regular.tint(outerTint),
            in: Circle()
          )
          .frame(width: 130, height: 130)
          .scaleEffect(pulse ? 1.06 : 1)

        Circle()
          .fill(.clear)
          .glassEffect(
            .regular.tint(isListening ? .red.opacity(0.55) : .accentColor.opacity(0.45)),
            in: Circle()
          )
          .frame(width: 20, height: 20)
      }
      .frame(width: 130, height: 130)
    }
    // Own gesture handling instead of a Button: the glass label swallowed
    // hover tracking, and layering hover onto the Button also killed its tap.
    // A plain shape with contentShape gives reliable hover + a real pressed
    // state, with the toggle firing on release.
    .contentShape(Circle())
    .scaleEffect(dotPressed ? 0.86 : (hoveringDot ? 1.06 : 1))
    .animation(.spring(response: 0.24, dampingFraction: 0.48), value: dotPressed)
    .animation(.smooth(duration: 0.18), value: hoveringDot)
    .scaleEffect(isAnalyzing ? 0.96 : 1)
    .opacity(isAnalyzing ? 0.7 : 1)
    .animation(.smooth(duration: 0.3), value: session.phase)
    .onHover { hovering in
      guard !isAnalyzing else { return }
      hoveringDot = hovering
    }
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { _ in
          guard !isAnalyzing else { return }
          dotPressed = true
        }
        .onEnded { value in
          dotPressed = false
          guard !isAnalyzing else { return }
          // Only fire if released over the dot (a real tap, not a drag-away).
          let r: CGFloat = 65
          let dx = value.location.x - r
          let dy = value.location.y - r
          if dx * dx + dy * dy <= r * r {
            session.toggle()
          }
        }
    )
    .task(id: isListening) {
      guard isListening else {
        pulse = false
        return
      }
      while !Task.isCancelled {
        withAnimation(.easeInOut(duration: 1.1)) { pulse = true }
        try? await Task.sleep(for: .seconds(1.1))
        withAnimation(.easeInOut(duration: 1.1)) { pulse = false }
        try? await Task.sleep(for: .seconds(1.1))
      }
    }
  }

  private var statusLine: some View {
    Group {
      if let error = session.errorMessage {
        Text(error)
          .foregroundStyle(.red)
      } else {
        Text(statusText)
          .foregroundStyle(.secondary)
      }
    }
    .font(.system(.footnote, design: .rounded))
    .multilineTextAlignment(.center)
  }

  private var statusText: String {
    switch session.phase {
    case .idle: return "Tap to start fishing for insights."
    case .listening:
      return session.hasInsights
        ? "Listening & fishing — tap to stop."
        : "Listening — tap to stop."
    case .analyzing: return "Finding wider patterns…"
    case .showingInsights: return "Tap to start a new session."
    }
  }

}

#Preview {
  NavigationStack {
    ContentView(session: ListeningSession())
  }
}
