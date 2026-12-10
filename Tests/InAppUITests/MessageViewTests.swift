import UIKit
import XCTest
import TranthorSDK
@testable import TranthorInApp

/// Accessibility of the message views.
@MainActor
final class MessageViewTests: XCTestCase {
    private func view(_ item: InAppItem, _ layout: InAppMessageView.Layout = .sheet, image: UIImage? = nil,
                      scale: CGFloat = 1, height: CGFloat = 700) -> InAppMessageView {
        let view = InAppMessageView(item: item, layout: layout, image: image, textScale: scale, actions: InAppMessageView.Actions())
        view.frame = CGRect(x: 0, y: 0, width: 390, height: height)
        view.layoutIfNeeded()
        return view
    }

    func testTextScaleFollowsDynamicTypeUpTo1point4() {
        func scale(_ size: UIContentSizeCategory) -> CGFloat {
            inAppTextScale(for: UITraitCollection(preferredContentSizeCategory: size))
        }
        XCTAssertEqual(scale(.large), 1, accuracy: 0.01)
        XCTAssertGreaterThan(scale(.extraExtraLarge), 1.05)
        XCTAssertEqual(scale(.accessibilityExtraExtraExtraLarge), 1.4, accuracy: 0.001)
    }

    func testCloseAndButtonsAreLabelledAndAtLeast44Points() throws {
        for layout in [InAppMessageView.Layout.sheet, .dialog, .fullscreen, .banner] {
            let view = view(item(), layout)
            let close = try XCTUnwrap(view.find("tranthor.close"))
            XCTAssertEqual(close.accessibilityLabel, "Close")
            XCTAssertGreaterThanOrEqual(close.bounds.width, 44)
            XCTAssertGreaterThanOrEqual(close.bounds.height, 44)
            for id in ["tranthor.button.primary", "tranthor.button.secondary"] {
                let button = try XCTUnwrap(view.find(id), id)
                XCTAssertGreaterThanOrEqual(button.bounds.height, 44, id)
                // A button is spoken by its title.
                let title = (button as? UIButton)?.configuration?.attributedTitle.map { String($0.characters) } ?? ""
                XCTAssertFalse(title.isEmpty, id)
            }
        }
    }

    func testAnImageSpeaksItsAltTextAndIsHiddenWithoutOne() throws {
        let content: [String: JSONValue] = ["image": ["url": "https://c.example.com/a.png", "alt": "Coats", "placement": "above"]]
        let described = try XCTUnwrap(view(item(content: content), image: stubImage()).find("tranthor.image"))
        XCTAssertTrue(described.isAccessibilityElement)
        XCTAssertEqual(described.accessibilityLabel, "Coats")
        let silent: [String: JSONValue] = ["image": ["url": "https://c.example.com/a.png", "placement": "behind"]]
        let hidden = try XCTUnwrap(view(item(content: silent), image: stubImage()).find("tranthor.image"))
        XCTAssertFalse(hidden.isAccessibilityElement)
    }

    func testTitleAndBodyAreOnScreenAtTheFittedHeightUnderASafeArea() throws {
        for layout in [InAppMessageView.Layout.sheet, .dialog, .banner] {
            let view = InAppMessageView(item: item(), layout: layout, image: stubImage(), textScale: 1.4,
                                        actions: InAppMessageView.Actions())
            let height = view.systemLayoutSizeFitting(CGSize(width: 390, height: 0), withHorizontalFittingPriority: .required,
                                                      verticalFittingPriority: .fittingSizeLevel).height
            let controller = UIViewController()
            let window = UIWindow(windowScene: try activeScene())
            window.rootViewController = controller
            window.isHidden = false
            defer { window.isHidden = true }
            view.frame = CGRect(x: 0, y: window.safeAreaInsets.top + 20, width: 390, height: height)
            controller.view.addSubview(view)
            window.layoutIfNeeded()
            let scroll = try XCTUnwrap(view.descendants(UIScrollView.self).first)
            XCTAssertGreaterThanOrEqual(scroll.bounds.height + 0.5, scroll.contentSize.height, "\(layout)")
            XCTAssertGreaterThan(scroll.contentSize.height, 40, "\(layout)")
        }
    }

    func testALongButtonLabelWrapsRatherThanBeingCutOff() throws {
        let long = "Yes, send me the whole autumn collection with every new size and colour as it arrives"
        let content: [String: JSONValue] = ["buttons": [["id": "primary", "label": .string(long),
                                                         "action": ["type": "url", "url": "shop://a"]]]]
        for layout in [InAppMessageView.Layout.sheet, .banner] {
            let button = try XCTUnwrap(view(item(content: content), layout, scale: 1.4).find("tranthor.button.primary") as? UIButton)
            XCTAssertGreaterThan(button.bounds.height, 60, "\(layout)")
            XCTAssertEqual(button.configuration?.titleLineBreakMode, .byWordWrapping)
        }
    }

    func testTheTitleIsAHeader() throws {
        let title = try XCTUnwrap(view(item()).find("tranthor.title"))
        XCTAssertTrue(title.accessibilityTraits.contains(.header))
    }

    func testALongBodyScrollsRatherThanClipping() throws {
        let long = String(repeating: "Free shipping on every order this week. ", count: 80)
        for layout in [InAppMessageView.Layout.sheet, .banner] {
            let view = view(item(content: ["body": .string(long)]), layout, scale: 1.4, height: 360)
            let scroll = try XCTUnwrap(view.descendants(UIScrollView.self).first)
            XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
            XCTAssertEqual((view.find("tranthor.body") as? UILabel)?.numberOfLines, 0)
            let button = try XCTUnwrap(view.find("tranthor.button.primary"))
            XCTAssertTrue(view.bounds.contains(button.convert(button.bounds, to: view)), "Buttons stay on screen")
        }
    }

    func testUsesTheBrandFontOnlyWhenTheAppHasIt() throws {
        func font(_ family: String) throws -> UIFont {
            let themed = item(theme: ["fontFamily": .string(family)])
            return try XCTUnwrap((view(themed).find("tranthor.body") as? UILabel)?.font)
        }
        XCTAssertEqual(try font("Courier").familyName, "Courier")
        XCTAssertEqual(try font("No Such Font").familyName, UIFont.systemFont(ofSize: 16).familyName)
    }

    func testATapOnTheMessageIsOfferedOnlyWhenItHasAnAction() {
        var taps = 0
        let actions = InAppMessageView.Actions(tap: { taps += 1 })
        let plain = InAppMessageView(item: item(), layout: .banner, image: nil, textScale: 1, actions: actions)
        plain.tapped()
        XCTAssertEqual(taps, 0)
        let linked = InAppMessageView(item: item(content: ["tapAction": ["type": "url", "url": "shop://a"]]),
                                      layout: .banner, image: nil, textScale: 1, actions: actions)
        linked.tapped()
        XCTAssertEqual(taps, 1)
    }
}
