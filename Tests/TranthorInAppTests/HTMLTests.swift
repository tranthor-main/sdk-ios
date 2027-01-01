import Foundation
import XCTest
import TranthorSDK
@testable import TranthorInApp

final class HTMLTests: XCTestCase {
    private let buttons = [InAppButton(id: "primary", label: "Shop", action: .url("shop://sale")),
                           InAppButton(id: "secondary", label: "Not now", action: .dismiss)]

    func testReadsTheHTMLOfAMessage() throws {
        let item = try XCTUnwrap(InAppItem.parse(rawItem("m1", ["format": "html", "content": ["html": "<h1>Hi</h1>"]])))
        XCTAssertEqual(item.format, .html)
        XCTAssertEqual(item.content.html, "<h1>Hi</h1>")
        let modal = try XCTUnwrap(InAppItem.parse(rawItem("m2", ["format": "modal", "content": ["html": "<h1>Hi</h1>"]])))
        XCTAssertNil(modal.content.html, "Only an HTML message has any")
    }

    func testDrawsOnlyHTMLOfASensibleSize() {
        XCTAssertFalse(InAppHTML.canDraw(nil))
        XCTAssertFalse(InAppHTML.canDraw(""))
        XCTAssertTrue(InAppHTML.canDraw(String(repeating: "a", count: InAppHTML.maximumLength)))
        XCTAssertFalse(InAppHTML.canDraw(String(repeating: "a", count: InAppHTML.maximumLength + 1)))
    }

    func testThePolicyRunsNoScriptAndConnectsNowhere() {
        let page = InAppHTML.document("<p>Hi</p>", allowedHosts: nil)
        for rule in ["default-src 'none'", "script-src 'none'", "connect-src 'none'", "frame-src 'none'", "form-action 'none'",
                     "base-uri 'none'", "img-src https:;", "font-src https:;", "style-src 'unsafe-inline';"] {
            XCTAssertTrue(page.contains(rule), rule)
        }
        XCTAssertTrue(page.contains("<body><p>Hi</p></body>"))
    }

    func testImagesAndFontsLoadOnlyFromTheHostsTheAppNames() {
        let page = InAppHTML.document("", allowedHosts: ["cdn.example.com", "x.com; script-src *", "a b", "y.com\n"])
        XCTAssertTrue(page.contains("img-src https://cdn.example.com;"))
        XCTAssertTrue(page.contains("font-src https://cdn.example.com;"))
        XCTAssertFalse(page.contains("x.com"))
        XCTAssertFalse(page.contains("y.com"))
        XCTAssertTrue(InAppHTML.document("", allowedHosts: []).contains("img-src 'none'"))
    }

    func testAMarkedButtonDoesWhatThatButtonDoes() {
        XCTAssertEqual(InAppHTML.event(["action": "tap", "button": "primary"], buttons: buttons), .tap(InAppMessageTap(button: buttons[0])))
        XCTAssertEqual(InAppHTML.event(["action": "tap", "button": "secondary"], buttons: buttons), .tap(InAppMessageTap(button: buttons[1])))
        XCTAssertNil(InAppHTML.event(["action": "tap", "button": "third"], buttons: buttons))
    }

    func testALinkGoesFirstAndCountsForAButtonThatGoesSomewhere() {
        let link = "https://shop.example.com/x"
        XCTAssertEqual(InAppHTML.event(["action": "tap", "link": link], buttons: buttons), .tap(InAppMessageTap(link: link)))
        XCTAssertEqual(InAppHTML.event(["action": "tap", "button": "primary", "link": link], buttons: buttons),
                       .tap(InAppMessageTap(button: buttons[0], link: link)))
        XCTAssertEqual(InAppHTML.event(["action": "tap", "button": "secondary", "link": link], buttons: buttons), .tap(InAppMessageTap(link: link)))
    }

    func testAnUnsafeLinkIsNothing() {
        for link in ["javascript:alert(1)", "data:text/html,x", "file:///etc/passwd", "http://example.com", "#top", ""] {
            XCTAssertNil(InAppHTML.event(["action": "tap", "link": link], buttons: buttons), link)
        }
    }

    func testReadsCloseAndLayoutAndIgnoresTheRest() {
        XCTAssertEqual(InAppHTML.event(["action": "close"], buttons: []), .close)
        XCTAssertEqual(InAppHTML.event(["action": "layout", "hasClose": true, "top": "rgb(255, 0, 51)", "bottom": "url(x)"], buttons: []),
                       .layout(.init(hasClose: true, top: .init(red: 1, green: 0, blue: 0.2), bottom: nil)))
        XCTAssertNil(InAppHTML.event(["action": "open"], buttons: buttons))
        XCTAssertNil(InAppHTML.event([:], buttons: buttons))
        XCTAssertNil(InAppHTML.color("rgb(1, 2)"))
        XCTAssertNil(InAppHTML.color("rgb(1, 2, 999)"))
    }

    func testALinkInsideTheMessageIsAClickEvenOnAButtonThatCloses() {
        let item = InAppItem.parse(rawItem("m1", ["format": "html", "content": ["html": "x"]]))!
        for button in [nil, buttons[1]] {
            let reports = InAppTapRule.reports(for: item, button: button, link: "shop://x")
            XCTAssertEqual(reports.map(\.type), [.clicked])
        }
    }
}

/// When the server is asked for HTML, and what a tap in it reports and opens.
@MainActor
final class HTMLDisplayTests: InAppTestCase {
    private func html(_ id: String) -> JSONValue { rawItem(id, ["format": "html", "content": ["html": "<p>Hi</p>"]]) }

    func testAsksForHTMLOnlyWhenTheSDKDrawsIt() async throws {
        let drawing = harness()
        drawing.presenter.drawsHTML = true
        try await drawing.start()
        XCTAssertEqual(drawing.api.feedRequests.first?.body["formats"], ["modal", "banner", "fullscreen", "html"])
        let manual = harness()
        manual.presenter.drawsHTML = true
        try await manual.start(InAppConfiguration(autoDisplay: false))
        XCTAssertEqual(manual.api.feedRequests.first?.body["formats"], ["modal", "banner", "fullscreen"])
    }

    func testAStoredHTMLMessageIsNotHandedToAnAppThatDrawsItself() async throws {
        let h = harness()
        h.presenter.drawsHTML = true
        h.api.answer("feed", feed([html("m1"), rawItem("m2")]))
        try await h.start(foreground: false)
        await h.inApp.refresh()
        let before = await h.messageIds
        XCTAssertEqual(before, ["m1", "m2"])
        h.api.answer("feed", .offline)
        try await h.relaunch(InAppConfiguration(autoDisplay: false))
        let after = await h.inApp.fetchMessages().map(\.id)
        XCTAssertEqual(after, ["m2"])
    }

    func testALinkInTheHTMLIsReportedAsAClickAndOpensUnderTheLinkRules() async throws {
        let h = harness()
        h.presenter.drawsHTML = true
        h.api.answer("feed", feed([html("m1")]))
        try await h.start(InAppConfiguration(allowedLinkPrefixes: ["shop://"]))
        let shown = try XCTUnwrap(h.presenter.current)
        await shown.events.shown()
        await shown.events.tapped(InAppMessageTap(link: "shop://coats"))
        await h.settle()
        XCTAssertEqual(h.opened.map(\.absoluteString), ["shop://coats"])
        await h.advance(2)
        let reported = h.api.eventRequests.flatMap { $0.body["events"]?.array ?? [] }.compactMap { $0["type"]?.string }
        XCTAssertEqual(reported, ["shown", "clicked"])
        let another = harness()
        another.presenter.drawsHTML = true
        another.api.answer("feed", feed([html("m2")]))
        try await another.start(InAppConfiguration(allowedLinkPrefixes: ["shop://"]))
        await another.presenter.current?.events.tapped(InAppMessageTap(link: "https://elsewhere.example.com"))
        await another.settle()
        XCTAssertEqual(another.opened, [])
    }
}
