import SwiftUI
import UIKit
import XCTest
import TranthorSDK
@testable import TranthorInApp

/// Each format at 1x and 1.4x text, in a light and a dark brand.
@MainActor
final class SnapshotTests: XCTestCase {
    private func message(_ item: InAppItem, _ layout: InAppMessageView.Layout, image: UIImage? = nil,
                         scale: CGFloat = 1) -> InAppMessageView {
        InAppMessageView(item: item, layout: layout, image: image, textScale: scale, actions: InAppMessageView.Actions())
    }
    private func picture(_ extra: [String: JSONValue] = [:], placement: String = "above") -> [String: JSONValue] {
        var content = extra
        content["image"] = ["url": "https://cdn.example.com/a.png", "alt": "Coats", "placement": .string(placement)]
        return content
    }

    func testTheComparisonSeesADifference() throws {
        let plain = stubImage()
        XCTAssertEqual(Snapshot.difference(plain, plain), 0)
        XCTAssertNil(Snapshot.difference(plain, stubImage(width: 401)))
        let other = UIGraphicsImageRenderer(size: plain.size, format: plain.imageRendererFormat).image { context in
            plain.draw(at: .zero)
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        XCTAssertGreaterThan(try XCTUnwrap(Snapshot.difference(plain, other)), 0.05)
    }

    func testModalSheetLight() async throws {
        let view = message(item(content: picture()), .sheet, image: stubImage())
        try Snapshot.assert(try await Snapshot.image(of: view, width: 390), "modal-sheet-light-1x")
    }
    func testModalSheetDarkLargeText() async throws {
        let view = message(item(theme: darkTheme), .sheet, scale: 1.4)
        try Snapshot.assert(try await Snapshot.image(of: view, width: 390), "modal-sheet-dark-1.4x")
    }
    func testModalDialog() async throws {
        let view = message(item(), .dialog)
        try Snapshot.assert(try await Snapshot.image(of: view, width: 320), "modal-dialog-light-1x")
    }
    func testFullScreenLight() async throws {
        let view = message(item(format: "fullscreen", content: picture()), .fullscreen, image: stubImage())
        try Snapshot.assert(try await Snapshot.image(of: view, width: 390, height: 760), "fullscreen-light-1x")
    }
    func testFullScreenDarkImageBehindLargeText() async throws {
        let view = message(item(format: "fullscreen", content: picture(placement: "behind"), theme: darkTheme), .fullscreen,
                           image: stubImage(width: 390, height: 760), scale: 1.4)
        try Snapshot.assert(try await Snapshot.image(of: view, width: 390, height: 760), "fullscreen-dark-behind-1.4x")
    }
    func testBannerLight() async throws {
        let view = message(item(format: "banner", content: picture()), .banner, image: stubImage())
        try Snapshot.assert(try await Snapshot.image(of: view, width: 374), "banner-light-1x")
    }
    func testBannerDarkLargeText() async throws {
        let view = message(item(format: "banner", theme: darkTheme), .banner, scale: 1.4)
        try Snapshot.assert(try await Snapshot.image(of: view, width: 374), "banner-dark-1.4x")
    }

    private func card(_ id: String, title: String, theme: [String: JSONValue]? = nil, content: [String: JSONValue] = [:],
                      extra: [String: JSONValue] = [:]) -> InAppItem {
        var all: [String: JSONValue] = ["title": .string(title), "body": "Free shipping until Sunday.",
                                        "buttons": [["id": "primary", "label": "See offer", "action": ["type": "url", "url": "shop://o"]]]]
        for (key, value) in content { all[key] = value }
        var fields: [String: JSONValue] = ["kind": "card", "format": nil]
        for (key, value) in extra { fields[key] = value }
        return item(id, content: all, theme: theme, extra: fields)
    }

    private func hosted<Content: View>(_ view: Content, size: CGSize) async throws -> UIImage {
        try await Snapshot.image(of: UIHostingController(rootView: view), size: size)
    }

    func testContentCardLight() async throws {
        let view = TranthorContentCardView(card: card("c1", title: "Summer sale", content: picture()), image: stubImage())
            .padding(16).frame(maxHeight: .infinity, alignment: .top)
        try Snapshot.assert(try await hosted(view, size: CGSize(width: 390, height: 480)), "card-light-1x")
    }
    func testContentCardDarkLargeText() async throws {
        let view = TranthorContentCardView(card: card("c1", title: "Points expire soon", theme: darkTheme), image: nil)
            .environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge)
            .padding(16).frame(maxHeight: .infinity, alignment: .top)
        try Snapshot.assert(try await hosted(view, size: CGSize(width: 390, height: 480)), "card-dark-1.4x")
    }
    func testContentCardImageBehind() async throws {
        let view = TranthorContentCardView(card: card("c1", title: "New coats", content: picture(placement: "behind")),
                                           image: stubImage())
            .padding(16).frame(maxHeight: .infinity, alignment: .top)
        try Snapshot.assert(try await hosted(view, size: CGSize(width: 390, height: 360)), "card-image-behind-1x")
    }
    func testContentCardList() async throws {
        let cards = [card("c1", title: "Pinned: your welcome gift", extra: ["pinned": true]),
                     card("c2", title: "Summer sale", theme: darkTheme),
                     card("c3", title: "Order 1042 delivered", extra: ["read": true])]
        // Below where the status bar would be, where iOS 26 blurs whatever scrolls under it.
        let view = InAppCardRows(cards: cards, style: TranthorInAppStyle(), image: { _ in nil }).padding(.top, 64)
        try Snapshot.assert(try await hosted(view, size: CGSize(width: 390, height: 760)), "card-list")
    }
    func testEmptyContentCardList() async throws {
        let view = InAppCardRows(cards: [], style: TranthorInAppStyle(), image: { _ in nil })
        try Snapshot.assert(try await hosted(view, size: CGSize(width: 390, height: 300)), "card-list-empty")
    }
}
