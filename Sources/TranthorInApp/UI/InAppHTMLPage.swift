#if canImport(WebKit)
import Foundation
import WebKit

/// The web view an HTML message is drawn in. The message's own scripts are off, nothing in it can navigate, and it
/// keeps no cookies or storage; the SDK's bridge runs apart from it, in its own JavaScript world.
@MainActor
final class InAppHTMLPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// The content controller keeps its handlers alive, so it is given this and not the page.
    private final class Handler: NSObject, WKScriptMessageHandler {
        weak var page: InAppHTMLPage?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let page, let body = message.body as? [String: Any],
                  let event = InAppHTML.event(body, buttons: page.buttons) else { return }
            if case .layout(let layout) = event { page.layout = layout }
            page.onEvent(event)
        }
    }

    private static let world = WKContentWorld.world(name: "tranthor")
    let webView: WKWebView
    var onEvent: @MainActor (InAppHTML.Event) -> Void = { _ in }
    /// What was measured last, for a view that starts listening later.
    private(set) var layout: InAppHTML.Layout?
    /// The page's process ended: nothing of the message is left. It can end before anyone listens, so it is kept too.
    var onGone: @MainActor () -> Void = {}
    private(set) var isGone = false
    private let buttons: [InAppButton]
    private var document = ""
    private var loaded = false
    private var finished = false
    private var waiting: CheckedContinuation<Void, Never>?

    init(buttons: [InAppButton]) {
        self.buttons = buttons
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        #if os(iOS)
        configuration.dataDetectorTypes = []
        #endif
        configuration.userContentController.addUserScript(WKUserScript(
            source: InAppHTML.bridge, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
        let handler = Handler()
        configuration.userContentController.add(handler, contentWorld: Self.world, name: InAppHTML.bridgeName)
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        handler.page = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
    }

    func load(_ html: String, allowedHosts: [String]?) {
        document = InAppHTML.document(html, allowedHosts: allowedHosts)
        webView.loadHTMLString(document, baseURL: nil)
    }

    /// Draws the message again after its process ended.
    func reload() {
        loaded = false
        isGone = false
        webView.loadHTMLString(document, baseURL: nil)
    }

    /// Waits until the message and its pictures are in, so it is not shown as an empty page, but no longer than `seconds`.
    func ready(within seconds: Double) async {
        guard !finished else { return }
        let limit = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { self?.finish() }
        }
        await withCheckedContinuation { waiting = $0 }
        limit.cancel()
    }

    private func finish() {
        finished = true
        waiting?.resume()
        waiting = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish() }

    /// Only the message itself is ever loaded: links, forms and refreshes go nowhere.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !loaded, navigationAction.navigationType == .other, navigationAction.request.url?.absoluteString == "about:blank",
              navigationAction.targetFrame?.isMainFrame == true else { return .cancel }
        loaded = true
        return .allow
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        layout = nil
        isGone = true
        finish()
        onGone()
    }
}
#endif
