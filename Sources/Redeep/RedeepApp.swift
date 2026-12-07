import SwiftUI
import AppKit
import RedeepCore

@main
struct RedeepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var connectionsStore = ConnectionsStore()

    var body: some Scene {
        // The Connections window is the main scene — it opens at launch.
        // A single-window scene: the Window menu lists it automatically and
        // openWindow(id:) never creates a duplicate.
        Window("Connections", id: "connections") {
            ConnectionsView()
                .environmentObject(connectionsStore)
        }
        .defaultSize(width: 640, height: 480)
        .windowResizability(.contentMinSize)
        .commands {
            // The app has no settings — the Settings command stays visible
            // but disabled.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {}
                    .disabled(true)
            }
            // Session windows are opened by connecting — the default
            // "New Session Window" command is not meaningful here.
            CommandGroup(replacing: .newItem) {
                Button("New Session Window") {}
                    .disabled(true)
            }
        }

        // Session windows open on demand when the user connects. Each request
        // carries a unique ID, so each connection opens its own window.
        WindowGroup("Session", id: "session", for: SessionRequest.self) { request in
            SessionView(request: request.wrappedValue)
        }
        .windowResizability(.contentMinSize)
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

    /// Closing the last window (e.g. the Connections window) must not quit the
    /// app — the user can reopen it from the Window menu.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }
}

/// Makes the app the frontmost application so key events route to it.
@MainActor
func activateApp() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
}
