import SwiftUI
import RedeepCore

@main
struct RedeepApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 900, minHeight: 600)
        }
        .windowResizability(.contentMinSize)

        Settings {
            EmptyView()
        }
    }
}
