import SwiftUI

@main
struct FishingApp: App {
  @State private var session = ListeningSession()

  var body: some Scene {
    WindowGroup {
      NavigationStack {
        ContentView(session: session)
      }
      #if os(macOS)
      .frame(minWidth: 480, idealWidth: 480, minHeight: 640, idealHeight: 640)
      #endif
    }
    #if os(macOS)
    .defaultSize(width: 480, height: 640)
    .windowResizability(.contentSize)
    #endif
  }
}
