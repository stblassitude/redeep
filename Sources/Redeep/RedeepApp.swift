import SwiftUI
import AppKit
import RedeepCore

@main
struct RedeepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var connectionsStore = ConnectionsStore()
    @StateObject private var scaleController = SessionScaleController()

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
            // "About Redeep" opens the app's own About window instead of the
            // standard panel, so it can link to the repository and credit
            // FreeRDP.
            CommandGroup(replacing: .appInfo) {
                AboutMenuButton()
            }
            // Help → Redeep Help opens the app's Help window.
            CommandGroup(replacing: .help) {
                HelpMenuButton()
            }
            // Help → Check for Updates… looks for a newer GitHub release.
            CommandGroup(after: .help) {
                Button("Check for Updates…") {
                    UpdateController.shared.checkForUpdates()
                }
            }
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
            // Window scaling commands — only meaningful when the frontmost
            // session window is in scaling mode (the host does not support
            // framebuffer resize, so the framebuffer is drawn scaled).
            CommandGroup(after: .windowSize) {
                Button("Reset Scale to 100%") {
                    scaleController.resetTo100Percent()
                }
                .disabled(!scaleController.isScalingMode)

                Button("Increase Scale") {
                    scaleController.increaseScale()
                }
                .disabled(!scaleController.isScalingMode)

                Button("Decrease Scale") {
                    scaleController.decreaseScale()
                }
                .disabled(!scaleController.isScalingMode)
            }
        }

        // Session windows open on demand when the user connects. Each request
        // carries a unique ID, so each connection opens its own window.
        WindowGroup("Session", id: "session", for: SessionRequest.self) { request in
            SessionView(request: request.wrappedValue)
                .environmentObject(scaleController)
        }
        // Follows the content: the status panel is fixed-size, the session
        // view has a minimum size and no maximum.
        .windowResizability(.contentSize)
        // The window opens as the status panel, centered on the screen; the
        // session window later grows around that center.
        .defaultWindowPlacement { _, _ in WindowPlacement(.center) }

        // The About window: opened from the app menu only, never at launch or
        // by state restoration.
        Window("About Redeep", id: "about") {
            AboutView()
                .windowMinimizeBehavior(.disabled)
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .defaultWindowPlacement { _, _ in WindowPlacement(.center) }
        .commandsRemoved()

        // Redeep Help: opened from the Help menu or a help button, never at
        // launch or by state restoration. Listed in the Window menu.
        Window("Redeep Help", id: HelpController.windowID) {
            HelpView()
        }
        .defaultSize(width: 760, height: 680)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
    }
}

/// The "Redeep Help" menu item — a view, so it can reach `openWindow`.
private struct HelpMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Redeep Help") {
            HelpController.shared.show(.overview, openWindow: openWindow)
        }
        .keyboardShortcut("?", modifiers: .command)
    }
}

/// The "About Redeep" menu item — a view, so it can reach `openWindow`.
private struct AboutMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("About Redeep") {
            openWindow(id: "about")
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
        HelpController.registerHelpBook()
        // Background update check — at most once a day; silent unless an
        // update is available.
        UpdateController.shared.checkAutomaticallyIfDue()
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
