import Foundation
import XCTest
import TranthorSDK
@testable import TranthorInApp

final class ParsingTests: XCTestCase {
    func testReadsAnItemAsTheServerServesIt() throws {
        let item = try XCTUnwrap(InAppItem.parse(rawItem("m1")))
        XCTAssertEqual(item.id, "m1")
        XCTAssertEqual(item.kind, .message)
        XCTAssertEqual(item.format, .modal)
        XCTAssertEqual(item.createdAt, testNow.addingTimeInterval(-3600))
        XCTAssertEqual(item.expiresAt, testNow.addingTimeInterval(14 * 86400 - 3600))
        XCTAssertEqual(item.content.title, "Welcome, Sam")
        XCTAssertEqual(item.content.buttons.map(\.id), ["primary", "secondary"])
        XCTAssertEqual(item.content.buttons.map(\.action), [.url("shop://sale"), .dismiss])
        XCTAssertEqual(item.content.data, ["campaign": "welcome"])
        XCTAssertEqual(item.content.presentation, .auto)
        XCTAssertEqual(item.theme.buttonBackground, "#C8A24B")
        XCTAssertEqual(item.theme.cornerRadius, 12)
        XCTAssertEqual(item.theme.fontFamily, "Inter")
    }

    func testAcceptsADateWithoutMilliseconds() throws {
        let item = try XCTUnwrap(InAppItem.parse(rawItem("m1", ["createdAt": "2026-12-07T09:00:00Z"])))
        XCTAssertEqual(item.createdAt, testNow.addingTimeInterval(-3600))
    }

    func testNarrowsWhatItCannotTrust() throws {
        let item = try XCTUnwrap(InAppItem.parse(rawItem("m1", [
            "theme": ["background": "red;}x{", "text": "#123", "cornerRadius": "9px", "fontFamily": "Inter\"; x"],
            "content": [
                "title": ["no": "string"], "body": "Hi",
                "image": ["url": "http://insecure.example.com/a.png", "placement": "above"],
                "buttons": [["id": "primary", "label": "Do", "action": ["type": "request_push_permission"]]]]])))
        XCTAssertEqual(item.theme, InAppTheme(text: "#123"))
        XCTAssertNil(item.content.title)
        XCTAssertEqual(item.content.body, "Hi")
        XCTAssertNil(item.content.image)
        XCTAssertTrue(item.content.buttons.isEmpty)
    }

    func testReadsBannerImageAndTapAction() throws {
        let item = try XCTUnwrap(InAppItem.parse(rawItem("b1", [
            "format": "banner",
            "content": ["title": "Sale", "image": ["url": "https://cdn.example.com/a.png", "alt": "Coats", "placement": "behind"],
                        "tapAction": ["type": "url", "url": "shop://coats"],
                        "banner": ["position": "bottom", "autoDismissSeconds": 2]]])))
        XCTAssertEqual(item.content.image?.url.absoluteString, "https://cdn.example.com/a.png")
        XCTAssertEqual(item.content.image?.alt, "Coats")
        XCTAssertEqual(item.content.image?.placement, .behind)
        XCTAssertNil(item.content.image?.allowedHosts)
        XCTAssertEqual(item.content.tapAction, "shop://coats")
        // At least 5 seconds.
        XCTAssertEqual(item.content.banner, InAppContent.Banner(position: .bottom, autoDismissSeconds: 5))
    }

    func testSkipsAnUnreadableItem() {
        XCTAssertNil(InAppItem.parse(rawItem("m", ["v": 2])))
        XCTAssertNil(InAppItem.parse(rawItem("", [:])))
        XCTAssertNil(InAppItem.parse(rawItem("m", ["kind": "placement"])))
        XCTAssertNil(InAppItem.parse(rawItem("m", ["expiresAt": "not a date"])))
        XCTAssertNil(InAppItem.parse(["nonsense": true]))
        XCTAssertNil(InAppItem.parse(nil))
    }

    func testAnUnknownFormatIsKeptWithoutAFormat() throws {
        XCTAssertNil(try XCTUnwrap(InAppItem.parse(rawItem("m1", ["format": "hologram"]))).format)
    }
}

final class LinkTests: XCTestCase {
    func testAllowsHttpsAndAppSchemes() {
        for url in ["https://shop.example.com/sale", "shop://sale", "my.app+x://a"] {
            XCTAssertTrue(InAppLinks.isSafe(url), url)
        }
    }

    func testNeverAllowsDangerousSchemes() {
        for url in ["javascript://%0Aalert(1)", "data://text/html,x", "file:///etc/passwd", "http://shop.example.com",
                    "HTTP://shop.example.com", "intent://x", "vbscript://x", "blob://x", "about://blank",
                    "java\tscript://x", " shop://sale", "shop://sa le", "shop:sale", "//shop", ""] {
            XCTAssertFalse(InAppLinks.isSafe(url), url)
            XCTAssertFalse(InAppLinks.canOpen(url, allowedPrefixes: [url, "http", "file", "javascript:"]), url)
        }
    }

    func testOpensNothingByDefault() {
        XCTAssertFalse(InAppLinks.canOpen("https://shop.example.com/", allowedPrefixes: []))
        XCTAssertFalse(InAppLinks.canOpen("shop://sale", allowedPrefixes: [""]))
    }

    func testOpensUnderAnAllowedPrefix() {
        XCTAssertTrue(InAppLinks.canOpen("shop://sale", allowedPrefixes: ["shop://"]))
        XCTAssertTrue(InAppLinks.canOpen("https://shop.example.com/a?b=1", allowedPrefixes: ["https://shop.example.com/"]))
    }

    func testAHostOnlyPrefixDoesNotAllowALookalikeHost() {
        let allowed = ["https://shop.example.com"]
        for url in ["https://shop.example.com", "https://shop.example.com/a", "https://shop.example.com?a", "https://shop.example.com#a"] {
            XCTAssertTrue(InAppLinks.canOpen(url, allowedPrefixes: allowed), url)
        }
        for url in ["https://shop.example.com.evil.com", "https://shop.example.com@evil.com/", "https://shop.example.com:81/",
                    "https://shop.example.com\\@evil.com"] {
            XCTAssertFalse(InAppLinks.canOpen(url, allowedPrefixes: allowed), url)
        }
    }

    func testTheImageRuleIsHttpsWithAHostAndNoUserFromAnAllowedHost() {
        XCTAssertTrue(InAppLinks.isImage("https://cdn.example.com/a.png", allowedHosts: nil))
        XCTAssertTrue(InAppLinks.isImage("HTTPS://CDN.example.com/a.png", allowedHosts: ["cdn.example.com"]))
        XCTAssertTrue(InAppLinks.isImage("https://cdn.example.com/a.png", allowedHosts: ["CDN.example.com"]))
        for url in ["http://cdn.example.com/a.png", "file:///a.png", "https:///a.png", "https://user@cdn.example.com/a.png",
                    "https://cdn.example.com@evil.com/a.png", "https://cdn.example.com/a b.png", "shop://a.png"] {
            XCTAssertFalse(InAppLinks.isImage(url, allowedHosts: nil), url)
        }
        XCTAssertFalse(InAppLinks.isImage("https://evil.com/a.png", allowedHosts: ["cdn.example.com"]))
        XCTAssertFalse(InAppLinks.isImage("https://evil.com/a.png", allowedHosts: []))
    }
}
