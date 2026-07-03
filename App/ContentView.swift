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

      VStack(spacing: 16) {
        // Cards scroll in their own region up top so a long session can't push
        // the dot off-screen; the control stays pinned at the bottom.
        ScrollView {
          cardsArea
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.bottom)
        .mask(
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0),
              .init(color: .black, location: 0.06),
              .init(color: .black, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        )

        VStack(spacing: 12) {
          bigButton
          statusLine
          engineSelector
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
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

  /// Shows the live "what's happening" readings accumulated during the
  /// session, then appends the post-session insight pills once analysis
  /// finishes — insights add to the tray, they don't replace it.
  private var cardsArea: some View {
    GlassEffectContainer {
      FlowLayout(spacing: 8) {
        ForEach(session.feed) { entry in
          switch entry {
          case .ambient(let pill):
            GlassPill(symbolName: pill.symbolName, text: pill.label, bump: pill.bumpCount)
          case .insight(let pill):
            GlassPill(
              symbolName: pill.symbolName,
              text: pill.text,
              tint: pill.kind.tint,
              quoted: pill.kind == .quote
            )
          }
        }
      }
    }
    .frame(minHeight: 44)
    .animation(.smooth(duration: 0.35), value: session.feed.map(\.id))
  }

  /// The big dot's outer glass tint — the same hue, but noticeably stronger on
  /// hover so pointing at it clearly lights it up before a click.
  private var outerTint: Color {
    let base: Color = isListening ? .red : .accentColor
    let opacity = hoveringDot ? (isListening ? 0.5 : 0.42) : (isListening ? 0.3 : 0.22)
    return base.opacity(opacity)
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
