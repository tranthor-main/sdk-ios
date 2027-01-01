#if canImport(WebKit)
import WebKit
import XCTest
import TranthorSDK
@testable import TranthorInApp

/// The real web view: what the bridge reports, and what a message cannot do.
@MainActor
final class HTMLPageTests: XCTestCase {
    private var page: InAppHTMLPage!
    private var events: [InAppHTML.Event] = []
    private let buttons = [InAppButton(id: "primary", label: "Shop", action: .url("shop://sale")),
                           InAppButton(id: "secondary", label: "Not now", action: .dismiss)]
    private var layouts: [InAppHTML.Layout] {
        events.compactMap { if case .layout(let layout) = $0 { return layout } else { return nil } }
    }

    override func tearDown() async throws { page = nil }

    private func draw(_ html: String) async throws {
        page = InAppHTMLPage(buttons: buttons)
        page.onEvent = { [weak self] in self?.events.append($0) }
        page.webView.frame = CGRect(x: 0, y: 0, width: 393, height: 749)
        page.load(html, allowedHosts: nil)
        try await until("the bridge answers") { !self.layouts.isEmpty }
    }
    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { XCTFail("Timed out: \(what)"); throw CancellationError() }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
    private func run(_ script: String) async throws {
        _ = try await page.webView.callAsyncJavaScript(script + "; return true", arguments: [:], in: nil, contentWorld: .defaultClient)
    }
    private var taps: [InAppHTML.Event] { events.filter { if case .layout = $0 { return false } else { return true } } }

    func testReportsTapsOnWhatIsMarkedAndNavigatesNowhere() async throws {
        try await draw("""
        <button id="p" data-tr-button="primary"><span id="inner">Shop</span></button>
        <a id="l" href="https://shop.example.com/x">Link</a><a id="s" data-tr-button="secondary" href="javascript:alert(1)">No</a>
        <button id="c" data-tr-action="close">x</button><p id="t">Text</p>
        """)
        for id in ["inner", "l", "s", "t", "c"] { try await run("document.getElementById('\(id)').click()") }
        try await until("the taps arrive") { self.taps.count >= 4 }
        XCTAssertEqual(taps, [.tap(InAppMessageTap(button: buttons[0])), .tap(InAppMessageTap(link: "https://shop.example.com/x")),
                              .tap(InAppMessageTap(button: buttons[1])), .close])
        XCTAssertEqual(page.webView.url?.absoluteString, "about:blank")
    }

    func testTheMessagesOwnScriptsNeverRun() async throws {
        try await draw("""
        <p id="t">before</p><script>document.getElementById('t').textContent = 'script'</script>
        <img src="x" onerror="document.getElementById('t').textContent = 'handler'">
        <button id="b" onclick="document.getElementById('t').textContent = 'click'">b</button>
        """)
        try await run("document.getElementById('b').click()")
        try await Task.sleep(nanoseconds: 300_000_000)
        let text = try await page.webView.callAsyncJavaScript("return document.getElementById('t').textContent", arguments: [:],
                                                              in: nil, contentWorld: .defaultClient) as? String
        XCTAssertEqual(text, "before")
        // Nor can the page reach the bridge.
        let reachable = try await page.webView.callAsyncJavaScript(
            "return Boolean(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.tranthor)",
            arguments: [:], in: nil, contentWorld: .page) as? Bool
        XCTAssertNotEqual(reachable, true)
    }

    func testARefreshAFormAndAFrameGoNowhere() async throws {
        try await draw("""
        <meta http-equiv="refresh" content="0;url=https://example.com/away">
        <iframe src="https://example.com/frame"></iframe>
        <form id="f" action="https://example.com/form"><input name="a" value="b"></form><p id="t">here</p>
        """)
        try await run("document.getElementById('f').submit()")
        try await run("setTimeout(function () { location.href = 'https://example.com/moved' }, 0)")
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(page.webView.url?.absoluteString, "about:blank")
        let text = try await page.webView.callAsyncJavaScript("return document.getElementById('t').textContent", arguments: [:],
                                                              in: nil, contentWorld: .defaultClient) as? String
        XCTAssertEqual(text, "here")
    }

    func testKnowsWhetherTheMessageCanBeClosedAndItsEdgeColors() async throws {
        try await draw("""
        <div style="height:100vh;background:#0b3d2e"><button data-tr-action="close" style="width:44px;height:44px">x</button></div>
        """)
        XCTAssertEqual(layouts.last?.hasClose, true)
        XCTAssertEqual(layouts.last?.top, .init(red: 11 / 255, green: 61 / 255, blue: 46 / 255))
        XCTAssertEqual(layouts.last?.bottom, layouts.last?.top)
    }

    func testASeeThroughEdgeHasNoColorOfItsOwn() async throws {
        for html in ["<div style=\"opacity:.5\"><div style=\"height:100vh;background:#0b3d2e\"></div></div>",
                     "<div style=\"background:#fff\"><div style=\"height:100vh;background:rgba(0,0,0,.5)\"></div></div>"] {
            events = []
            try await draw(html)
            let layout = try XCTUnwrap(layouts.last)
            XCTAssertNil(layout.top, html)
            XCTAssertNil(layout.bottom, html)
        }
    }

    func testAnInvisibleLayerLetsTheColorBehindItThrough() async throws {
        try await draw("""
        <div style="background:#0b3d2e"><div style="height:100vh;background:rgba(255,0,0,0)"></div></div>
        """)
        XCTAssertEqual(layouts.last?.top, .init(red: 11 / 255, green: 61 / 255, blue: 46 / 255))
    }

    func testRemembersThatItsProcessEnded() async throws {
        try await draw("<p>Hi</p>")
        XCTAssertFalse(page.isGone)
        page.webViewWebContentProcessDidTerminate(page.webView)
        XCTAssertTrue(page.isGone)
        XCTAssertNil(page.layout)
    }

    func testAHiddenOrCoveredCloseControlDoesNotCount() async throws {
        events = []
        try await draw("<button disabled data-tr-action=\"close\" style=\"width:44px;height:44px\">x</button>")
        XCTAssertEqual(layouts.last?.hasClose, false, "disabled")
        for style in ["display:none", "opacity:0", "position:absolute;top:-80px", "width:4px;height:4px;padding:0;border:0;overflow:hidden"] {
            events = []
            try await draw("<button data-tr-action=\"close\" style=\"\(style)\">x</button>")
            XCTAssertEqual(layouts.last?.hasClose, false, style)
        }
        events = []
        try await draw("""
        <button data-tr-action="close" style="width:44px;height:44px">x</button><div style="position:fixed;inset:0;background:#fff"></div>
        """)
        XCTAssertEqual(layouts.last?.hasClose, false, "covered")
    }

    func testTellsWhenACloseControlArrivesOrGoes() async throws {
        try await draw("<div id=\"card\" style=\"opacity:0\"><button data-tr-action=\"close\" style=\"width:44px;height:44px\">x</button></div>")
        XCTAssertEqual(layouts.last?.hasClose, false)
        try await run("document.getElementById('card').style.opacity = 1")
        try await until("it is found") { self.layouts.last?.hasClose == true }
        try await run("document.getElementById('card').style.display = 'none'")
        try await until("it is missed") { self.layouts.last?.hasClose == false }
    }

    func testIsReadyOnceDrawn() async throws {
        page = InAppHTMLPage(buttons: buttons)
        page.load("<p id=\"t\">Hi</p>", allowedHosts: nil)
        await page.ready(within: 20)
        XCTAssertNotNil(page.layout)
        await page.ready(within: 20)
    }
}
#endif
