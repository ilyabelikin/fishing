import SwiftUI

/// A single Liquid Glass pill — used for both live "what's happening" readings
/// and post-session insights. `tint` differentiates insight kinds at a glance.
struct GlassPill: View {
  let symbolName: String
  let text: String
  var tint: Color = .primary
  /// Renders the label italic and quote-wrapped — used for verbatim quotes.
  var quoted: Bool = false
  /// When this value changes, the pill does a quick tap-like pulse — used to
  /// acknowledge a recurring ambient sound without adding a duplicate pill.
  var bump: Int = 0

  @State private var pulse = false
  @State private var hovering = false

  var body: some View {
    // A Button (not a raw gesture) so tapping a pill stays scroll-safe inside
    // the feed's ScrollView — the press cancels cleanly when a scroll starts,
    // on both Mac clicks and iPhone touches. Tapping gives it a playful pulse.
    Button {
      firePulse()
    } label: {
      content
    }
    .buttonStyle(PillButtonStyle())
    .onChange(of: bump) { firePulse() }
  }

  private var content: some View {
    HStack(alignment: .center, spacing: 6) {
      Image(systemName: symbolName)
        .font(.subheadline.weight(.semibold))
      Text(quoted ? "“\(text)”" : text)
        .font(.system(.subheadline, design: .rounded).weight(.medium))
        .italic(quoted)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(tint)
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
    .glassEffect(
      .regular.tint(tint.opacity(0.18)),
      in: RoundedRectangle(cornerRadius: 18, style: .continuous)
    )
    // Make the whole pill — glass and padding, not just the text — the tap and
    // hover target.
    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .scaleEffect(pulse ? 1.1 : (hovering ? 1.06 : 1), anchor: .center)
    .animation(.smooth(duration: 0.16), value: hovering)
    .onHover { hovering = $0 }
    .transition(.asymmetric(
      insertion: .scale(scale: 0.6).combined(with: .opacity),
      removal: .opacity
    ))
  }

  private func firePulse() {
    withAnimation(.spring(response: 0.18, dampingFraction: 0.45)) { pulse = true }
    Task {
      try? await Task.sleep(for: .milliseconds(200))
      withAnimation(.spring(response: 0.28, dampingFraction: 0.6)) { pulse = false }
    }
  }
}

/// A saved recording in the history: a wider, neutral, slightly larger pill
/// showing the date and the session's summary title. Sits above the live tray.
struct SavedSessionPill: View {
  let session: SavedSession
  /// Tap opens the recording's detail. Omit (default no-op) when the pill is
  /// itself the header of an already-open detail view.
  var onOpen: () -> Void = {}
  var onDelete: () -> Void = {}
  /// Hides the chevron affordance when the pill is used as a static header.
  var showsChevron = true

  @State private var hovering = false

  var body: some View {
    Button(action: onOpen) {
      HStack(spacing: 10) {
        Image(systemName: "bookmark.fill")
          .font(.system(.callout, design: .rounded).weight(.semibold))
          .foregroundStyle(.secondary)

        Text(session.displayDate)
          .font(.system(.subheadline, design: .rounded).weight(.medium))
          .foregroundStyle(.secondary)
          .layoutPriority(1)

        Text(session.title)
          .font(.system(.body, design: .rounded).weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(2)

        Spacer(minLength: 0)

        if showsChevron {
          Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .glassEffect(
        .regular.tint(.gray.opacity(0.16)),
        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
      )
      .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
      .scaleEffect(hovering ? 1.01 : 1)
      .animation(.smooth(duration: 0.16), value: hovering)
    }
    .buttonStyle(PillButtonStyle())
    .onHover { hovering = $0 }
    .contextMenu {
      Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
    }
    .transition(.asymmetric(
      insertion: .scale(scale: 0.85).combined(with: .opacity),
      removal: .opacity
    ))
  }
}

/// A pill's press feedback: a springy squash while held, released on tap.
/// Kept scroll-safe by riding on Button rather than a raw drag gesture.
private struct PillButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.92 : 1)
      .animation(.spring(response: 0.2, dampingFraction: 0.5), value: configuration.isPressed)
  }
}

/// A left-to-right, wrapping flow layout. Pills keep their own content-hugging
/// width and wrap onto a new line when the row fills up; a pill whose text
/// wraps to multiple lines grows in height and lifts its row accordingly.
struct FlowLayout: Layout {
  var spacing: CGFloat = 8
  /// Widest a single pill may get before its text wraps to another line.
  var maxItemWidth: CGFloat = 240

  /// The size a pill actually occupies: content-hugging in width (capped at
  /// `maxItemWidth`), and — crucially — measured at that capped width so a pill
  /// whose text wraps reports its true multi-line height. Measuring with
  /// `.unspecified` instead reports a single-line height, which is what made
  /// wrapped pills overlap the row beneath them.
  private func itemSize(_ subview: LayoutSubview) -> CGSize {
    let ideal = subview.sizeThatFits(.unspecified)
    let width = min(ideal.width, maxItemWidth)
    let bounded = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
    return CGSize(width: min(bounded.width, maxItemWidth), height: bounded.height)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let proposed = proposal.width ?? .infinity
    let maxWidth = proposed.isFinite ? proposed : .greatestFiniteMagnitude
    var x: CGFloat = 0
    var rowHeight: CGFloat = 0
    var totalHeight: CGFloat = 0
    var widest: CGFloat = 0

    for subview in subviews {
      let size = itemSize(subview)
      if x + size.width > maxWidth, x > 0 {
        widest = max(widest, x - spacing)
        x = 0
        totalHeight += rowHeight + spacing
        rowHeight = 0
      }
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    totalHeight += rowHeight
    widest = max(widest, x - spacing)

    return CGSize(width: proposed.isFinite ? proposed : widest, height: totalHeight)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var origin = CGPoint(x: bounds.minX, y: bounds.minY)
    var rowHeight: CGFloat = 0

    for subview in subviews {
      let size = itemSize(subview)
      if origin.x + size.width > bounds.maxX, origin.x > bounds.minX {
        origin.x = bounds.minX
        origin.y += rowHeight + spacing
        rowHeight = 0
      }
      subview.place(at: origin, proposal: ProposedViewSize(width: size.width, height: size.height))
      origin.x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
  }
}

/// A soft, blurred multi-color field behind the big button, echoing
/// join.the.dots's ambient glow so glass controls have color to refract.
struct AmbientGlow: View {
  var isActive: Bool

  var body: some View {
    ZStack {
      blob(Color(red: 0.36, green: 0.55, blue: 1.0), size: 300, x: -110, y: -120)
      blob(Color(red: 0.70, green: 0.42, blue: 0.96), size: 300, x: 120, y: -60)
      blob(Color(red: 1.0, green: 0.52, blue: 0.62), size: 280, x: 30, y: 110)
      blob(Color(red: 0.40, green: 0.85, blue: 0.80), size: 240, x: -80, y: 100)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .opacity(isActive ? 0.85 : 0.6)
    .saturation(isActive ? 1.1 : 0.9)
  }

  private func blob(_ color: Color, size: CGFloat, x: CGFloat, y: CGFloat) -> some View {
    Circle()
      .fill(color)
      .frame(width: size, height: size)
      .blur(radius: 60)
      .offset(x: x, y: y)
  }
}

extension InsightPill.Kind {
  var tint: Color {
    switch self {
    case .observation: return .blue
    case .suggestion: return .green
    case .quote: return .teal
    case .emotion: return .pink
    case .pattern: return .indigo
    }
  }

  var symbolName: String {
    switch self {
    case .observation: return "eye.fill"
    case .suggestion: return "lightbulb.fill"
    case .quote: return "text.quote"
    case .emotion: return "heart.fill"
    case .pattern: return "point.3.connected.trianglepath.dotted"
    }
  }
}

extension InsightPill {
  /// The icon shown on the pill. Topics and points use their kind's default;
  /// emotions pick an icon that actually reflects the feeling, matched from
  /// the emotion text with a neutral fallback for anything unrecognized.
  var symbolName: String {
    guard kind == .emotion else { return kind.symbolName }

    let t = text.lowercased()
    func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }

    switch true {
    case has(["calm", "relax", "peace", "content", "serene", "considered", "measured"]):
      return "leaf.fill"
    case has(["happy", "joy", "delight", "cheer", "pleased", "upbeat", "warm", "playful", "fond"]):
      return "face.smiling.fill"
    case has(["heated", "anger", "angry", "frustrat", "irritat", "hostile", "tense", "tension", "argument", "conflict"]):
      return "flame.fill"
    case has(["sad", "down", "unhappy", "disappoint", "grief", "somber", "melancholy", "gloom"]):
      return "cloud.rain.fill"
    case has(["fear", "afraid", "anxious", "anxiety", "nervous", "worried", "worry", "uneasy", "apprehens"]):
      return "wind"
    case has(["surprise", "shock", "astonish", "amaze", "unexpected"]):
      return "sparkles"
    case has(["disgust", "repuls", "revuls", "contempt", "distaste"]):
      return "hand.thumbsdown.fill"
    case has(["confus", "uncertain", "unsure", "puzzl", "ambigu", "hesitant", "doubt"]):
      return "questionmark.circle.fill"
    case has(["excit", "eager", "enthusiastic", "energ", "thrill"]):
      return "bolt.fill"
    case has(["love", "affection", "tender", "caring", "intimate"]):
      return "heart.fill"
    case has(["curious", "interest", "intrigue", "engaged"]):
      return "magnifyingglass"
    default:
      return "face.dashed.fill"
    }
  }
}
