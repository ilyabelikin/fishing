import SwiftUI

/// Settings sheet: pick the insight engine (on-device or Claude), and when
/// Claude is selected, see whether a key is stored, update it, test it, or
/// remove it. Reached from the gear in the top-right corner.
struct SettingsView: View {
  @Bindable var settings: EngineSettings

  @Environment(\.dismiss) private var dismiss

  @State private var apiKeyInput = ""
  @State private var keyTestState: KeyTestState = .idle
  /// Whether the editable key field is showing (adding a first key, or
  /// replacing an existing one). When false and a key exists, we show a masked
  /// summary instead.
  @State private var isEditingKey = false

  private enum KeyTestState: Equatable {
    case idle, testing, ok, failed(String)
  }

  var body: some View {
    NavigationStack {
      Form {
        engineSection
        aboutSection
      }
      .formStyle(.grouped)
      .navigationTitle("Settings")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    #if os(macOS)
    .frame(minWidth: 440, minHeight: 460)
    #endif
  }

  // MARK: - Engine

  private var engineSection: some View {
    Section {
      Picker("Engine", selection: $settings.engine) {
        ForEach(LLMEngine.allCases) { engine in
          Text(engine.displayName).tag(engine)
        }
      }

      if settings.engine == .onDevice, !OnDeviceEngine.isAvailable {
        Label(
          "On-device intelligence isn’t available on this device. Choose Claude instead.",
          systemImage: "exclamationmark.triangle.fill"
        )
        .foregroundStyle(.orange)
        .font(.callout)
      }

      if settings.engine == .claude {
        if settings.hasAPIKey && !isEditingKey {
          savedKeyView
        } else {
          editKeyView
        }
      }
    } header: {
      Text("Insight engine")
    } footer: {
      Text(
        settings.engine == .claude
          ? "Your key is stored in this device's Keychain and used only for your own requests. Only the derived transcript text is sent to Anthropic — never raw audio."
          : "Insights are generated entirely on-device with Apple Intelligence. Nothing leaves your device — no key, no network."
      )
    }
  }

  /// Shown when a key exists: a masked summary plus test / change / remove.
  @ViewBuilder
  private var savedKeyView: some View {
    LabeledContent("Claude API key") {
      Text(maskedKey)
        .monospaced()
        .foregroundStyle(.secondary)
    }

    HStack {
      Button("Change key") {
        apiKeyInput = ""
        keyTestState = .idle
        isEditingKey = true
      }

      Spacer()

      Button("Test key") { Task { await testKey() } }
        .disabled(isTesting)
    }

    testResultRow

    Button("Remove key", role: .destructive) {
      settings.clearAPIKey()
      keyTestState = .idle
      isEditingKey = false
    }
  }

  /// Shown when adding a first key or replacing an existing one.
  @ViewBuilder
  private var editKeyView: some View {
    SecureField("sk-ant-…", text: $apiKeyInput)
      #if os(iOS)
      .textInputAutocapitalization(.never)
      #endif
      .autocorrectionDisabled()

    HStack {
      Button(settings.hasAPIKey ? "Update key" : "Save key") {
        settings.saveAPIKey(apiKeyInput)
        apiKeyInput = ""
        keyTestState = .idle
        isEditingKey = false
      }
      .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

      if settings.hasAPIKey {
        Spacer()
        Button("Cancel") {
          apiKeyInput = ""
          isEditingKey = false
        }
      }
    }
  }

  /// The transient result of a "Test key" run (nothing when idle).
  @ViewBuilder
  private var testResultRow: some View {
    switch keyTestState {
    case .testing:
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("Testing…").foregroundStyle(.secondary)
      }
    case .ok:
      Label("Key works", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
    case .failed(let message):
      Label(message, systemImage: "xmark.octagon.fill")
        .foregroundStyle(.red)
        .font(.callout)
    case .idle:
      EmptyView()
    }
  }

  /// A masked view of the stored key — dots plus the last four characters, so
  /// the user can confirm which key is saved without exposing it.
  private var maskedKey: String {
    guard let key = Keychain.readAPIKey(), key.count >= 4 else { return "••••••••" }
    return "•••• •••• " + String(key.suffix(4))
  }

  private var isTesting: Bool {
    if case .testing = keyTestState { return true }
    return false
  }

  private func testKey() async {
    keyTestState = .testing
    do {
      try await InsightService.testAPIKey()
      keyTestState = .ok
    } catch {
      keyTestState = .failed(error.localizedDescription)
    }
  }

  // MARK: - About

  private var aboutSection: some View {
    Section("About") {
      LabeledContent("Version", value: versionString)
    }
  }

  private var versionString: String {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
    let build = info?["CFBundleVersion"] as? String ?? "—"
    return "\(short) (\(build))"
  }
}

#Preview {
  SettingsView(settings: EngineSettings())
}
