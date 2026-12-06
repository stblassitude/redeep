import SwiftUI
import AppKit
import RedeepCore

@main
struct RedeepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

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

/// Activates the app when it finishes launching.
///
/// When the binary is launched via `swift run` it is spawned by the Terminal,
/// which otherwise stays frontmost: the window opens and mouse events still
/// reach the fields (the blue focus ring appears), but every key event is
/// routed to the frontmost app — the Terminal. Forcing regular activation and
/// bringing the app to front makes the window the key window, so keyboard
/// input reaches the SwiftUI fields.
private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        activateApp()
    }
}

/// Makes the app the frontmost application so key events route to it.
@MainActor
func activateApp() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
}
