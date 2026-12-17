import SwiftUI
import WebKit

/// Redeep Help: the HTML pages in Resources/Help (one folder per language), shown in the app's own Help
/// window (`HelpView`, a WebKit view).
///
/// The packaged app also carries the pages as an Apple Help Book
/// (Contents/Resources/Redeep.help, built by scripts/package-app.sh), so that
/// Tips and the Help menu's search find them. The Help window reads the pages
/// from there.
///
/// Asking for a topic records the page to show and opens (or raises) the
/// Help window, which then loads it.
@MainActor
final class HelpController: ObservableObject {
    static let shared = HelpController()

    enum Topic {
        case overview
        case connectionSettings

        /// The page, with the anchor of the topic on it.
        var path: (page: String, anchor: String) {
            switch self {
            case .overview: ("index.html", "redeep-help")
            case .connectionSettings: ("connection-settings.html", "connection-settings")
            }
        }
    }

    /// A request to show a page. Each request is new (its own ID), so asking
    /// for the topic already shown scrolls back to it.
    struct Request: Equatable {
        let id = UUID()
        let url: URL
    }

    /// The page the Help window should show.
    @Published private(set) var request: Request

    private init() {
        request = Request(url: Self.url(for: .overview))
    }

    /// Show a topic in the Help window, opening the window if needed.
    func show(_ topic: Topic, openWindow: OpenWindowAction) {
        request = Request(url: Self.url(for: topic))
        openWindow(id: Self.windowID)
    }

    static let windowID = "help"

    /// Register the help book with the system (Tips, the Help menu's search).
    /// macOS also finds it on its own for an app in /Applications. Call at
    /// launch; does nothing in development builds, which have no help book.
    static func registerHelpBook() {
        guard Bundle.main.object(forInfoDictionaryKey: "CFBundleHelpBookName") != nil else { return }
        NSHelpManager.shared.registerBooks(in: .main)
    }

    /// The folder with the help pages: the help book's Contents/Resources in
    /// the packaged app; in development builds (no app bundle), Resources/Help
    /// in the source tree, found from this file's path at build time. It holds
    /// one <language>.lproj folder of pages per language, and the shared
    /// stylesheet.
    static let directory: URL = {
        // resourceURL is relative to the bundle's URL; made absolute, so the
        // page URLs built from it (URLComponents drops a base URL) stay file
        // URLs. WKWebView.loadFileURL throws on anything else.
        if let bundled = Bundle.main.resourceURL?.absoluteURL
            .appendingPathComponent("Redeep.help/Contents/Resources", isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("en.lproj/index.html").path) {
            return bundled
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Sources/Redeep
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // repository root
            .appendingPathComponent("Resources/Help", isDirectory: true)
    }()

    /// The language folder to show: the language the app's menus and windows
    /// are in, so the help matches them. Development builds have no
    /// translations of their own, so there the user's preferred languages
    /// decide. English if no translation of the help fits.
    static let languageDirectory: URL = {
        let available = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".lproj") }
            .map { String($0.dropLast(".lproj".count)) }
        let appLanguages = Bundle.main.localizations.filter { $0 != "Base" }
        let preferences = appLanguages.count > 1 ? Bundle.main.preferredLocalizations : nil
        let language = Bundle.preferredLocalizations(from: available, forPreferences: preferences).first ?? "en"
        return directory.appendingPathComponent("\(language).lproj", isDirectory: true)
    }()

    private static func url(for topic: Topic) -> URL {
        var components = URLComponents(
            url: languageDirectory.appendingPathComponent(topic.path.page),
            resolvingAgainstBaseURL: true
        )!
        components.fragment = topic.path.anchor
        return components.url!
    }
}

/// The Help window's content: the help pages, with Back and Forward.
struct HelpView: View {
    @ObservedObject var controller = HelpController.shared
    @StateObject private var navigation = HelpNavigation()

    var body: some View {
        HelpWebView(request: controller.request, navigation: navigation)
            .frame(minWidth: 480, minHeight: 360)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        navigation.webView?.goBack()
                    } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                    .help("Back")
                    .disabled(!navigation.canGoBack)

                    Button {
                        navigation.webView?.goForward()
                    } label: {
                        Label("Forward", systemImage: "chevron.forward")
                    }
                    .help("Forward")
                    .disabled(!navigation.canGoForward)
                }
            }
    }
}

/// The web view's back/forward state, for the toolbar.
@MainActor
final class HelpNavigation: ObservableObject {
    @Published var canGoBack = false
    @Published var canGoForward = false
    weak var webView: WKWebView?
}

/// The WebKit view showing the help pages.
///
/// Pages in the help folder open here; any other link (a website, mail)
/// opens in its default app.
private struct HelpWebView: NSViewRepresentable {
    let request: HelpController.Request
    let navigation: HelpNavigation

    func makeCoordinator() -> Coordinator { Coordinator(navigation: navigation) }

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        navigation.webView = webView
        context.coordinator.observe(webView)
        context.coordinator.load(request, in: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.load(request, in: webView)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let navigation: HelpNavigation
        private var loadedRequestID: UUID?
        private var observations: [NSKeyValueObservation] = []

        init(navigation: HelpNavigation) {
            self.navigation = navigation
        }

        /// Load the request, once: SwiftUI calls updateNSView for many reasons.
        func load(_ request: HelpController.Request, in webView: WKWebView) {
            guard request.id != loadedRequestID else { return }
            loadedRequestID = request.id
            webView.loadFileURL(request.url, allowingReadAccessTo: HelpController.directory)
        }

        func observe(_ webView: WKWebView) {
            observations = [
                webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] webView, _ in
                    MainActor.assumeIsolated { self?.navigation.canGoBack = webView.canGoBack }
                },
                webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] webView, _ in
                    MainActor.assumeIsolated { self?.navigation.canGoForward = webView.canGoForward }
                },
            ]
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if url.isFileURL, url.standardizedFileURL.path.hasPrefix(HelpController.directory.standardizedFileURL.path) {
                decisionHandler(.allow)
                return
            }
            // Leaving the help: hand the link to its default app.
            if navigationAction.navigationType == .linkActivated {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}
