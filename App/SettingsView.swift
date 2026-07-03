import SwiftUI

struct SettingsView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var apiKey: String = Keychain.readAPIKey() ?? ""

  var body: some View {
    NavigationStack {
      Form {
        Section {
          SecureField("sk-ant-...", text: $apiKey)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
        } header: {
          Text("Claude API Key")
        } footer: {
          Text("Used to turn your session transcript into insights after you stop listening. Stored only in this device's Keychain and sent directly to Anthropic — there's no backend.")
        }
      }
      .navigationTitle("Settings")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            Keychain.saveAPIKey(apiKey)
            dismiss()
          }
        }
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
        }
      }
    }
  }
}

#Preview {
  SettingsView()
}
