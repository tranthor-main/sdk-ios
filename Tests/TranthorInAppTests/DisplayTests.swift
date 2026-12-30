import Foundation
import XCTest
import TranthorSDK
@testable import TranthorInApp

/// When messages go on screen, and the link rules.
@MainActor
final class DisplayTests: InAppTestCase {
    private func events(_ h: Harness) -> [(String, String, String?, String?)] {
        h.api.eventRequests.flatMap { $0.body["events"]?.array ?? [] }.map {
            ($0["itemId"]?.string ?? "", $0["type"]?.string ?? "", $0["buttonId"]?.string, $0["reason"]?.string)
        }
    }
    private func lines(_ h: Harness) -> [String] {
        events(h).map { [$0.0, $0.1, $0.2, $0.3].compactMap { $0 }.joined(separator: " ") }
    }

    func testShowsOneAtATimeWaitingTheMinimumIntervalAfterEachCloses() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1"), rawItem("m2")]))
        try await h.start()
        XCTAssertEqual(h.presenter.ids, ["m1"])
        await h.advance(120)
        XCTAssertEqual(h.presenter.ids, ["m1"], "Still on screen")
        h.presenter.close()
        await h.advance(29)
        XCTAssertEqual(h.presenter.ids, ["m1"])
        await h.advance(1)
        XCTAssertEqual(h.presenter.ids, ["m1", "m2"])
        h.presenter.close()
        await h.advance(120)
        XCTAssertEqual(h.presenter.ids, ["m1", "m2"], "Closed messages are not offered again")
    }

    func testOffersADeclinedMessageAgainAfterTheNextFetch() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1"), rawItem("m2")]), feed([], unchanged: true))
        let gate = Gate()
        try await h.start(InAppConfiguration(shouldShow: { item in item.id != "m1" || gate.open }))
        XCTAssertEqual(h.presenter.ids, ["m2"])
        h.presenter.close()
        await h.advance(30)
        XCTAssertEqual(h.presenter.ids, ["m2"])
        gate.open = true
        await h.advance(30)
        XCTAssertEqual(h.presenter.ids, ["m2", "m1"])
    }

    @MainActor final class Gate { var open = false }

    func testDoesNotShowAMessageThatExpiredWhileTheAppWasAsked() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]), feed([], unchanged: true))
        let clock = h.clock
        try await h.start(InAppConfiguration(shouldShow: { item in
            clock.jump(item.expiresAt.timeIntervalSince(clock.now) + 1)
            return true
        }))
        XCTAssertEqual(h.presenter.ids, [])
    }

    func testNeverShowsInManualModeInTheBackgroundOrForACard() async throws {
        let manual = harness()
        manual.api.answer("feed", feed([rawItem("m1")]))
        try await manual.start(InAppConfiguration(autoDisplay: false))
        XCTAssertEqual(manual.presenter.ids, [])
        let cards = harness()
        cards.api.answer("feed", feed([rawCard("c1")]))
        try await cards.start()
        XCTAssertEqual(cards.presenter.ids, [])
        let background = harness()
        background.api.answer("feed", feed([rawItem("m1")]))
        try await background.start(foreground: false)
        await background.inApp.refresh()
        await background.settle()
        XCTAssertEqual(background.presenter.ids, [])
        await background.inApp.enterForeground()
        await background.settle()
        XCTAssertEqual(background.presenter.ids, ["m1"])
    }

    func testWaitsWhenTheScreenIsNotReady() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1"), rawItem("m2")]))
        h.presenter.immediate = .notReady
        try await h.start()
        h.presenter.immediate = nil
        await h.advance(1)
        XCTAssertEqual(h.presenter.ids, ["m1", "m1"])
    }

    func testSkipsAMessageThatCannotBeDrawnAndShowsTheNext() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("unknown", ["format": "hologram"]), rawItem("m1"), rawItem("m2")]))
        try await h.start()
        XCTAssertEqual(h.presenter.ids, ["m1"])
        h.presenter.close(.skipped)
        await h.settle()
        XCTAssertEqual(h.presenter.ids, ["m1", "m2"], "No interval after a skip")
    }

    func testShowsACachedMessageOffline() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]))
        try await h.start(foreground: false)
        await h.inApp.refresh()
        h.api.answer("feed", .offline)
        try await h.relaunch()
        XCTAssertEqual(h.presenter.ids, ["m1"])
    }

    func testTakesDownAMessageOfThePreviousCustomerWithoutReporting() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]), feed([]))
        try await h.start()
        let events = h.presenter.current?.events
        try await h.sdk.reset()
        await h.settle()
        XCTAssertEqual(h.presenter.dismissals, 1)
        await events?.dismissed(.closeButton)
        await h.advance(2)
        XCTAssertEqual(lines(h), [])
    }

    func testReportsShownThenAClickOnAButtonAndOpensNothingByDefault() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]))
        try await h.start()
        let shown = try XCTUnwrap(h.presenter.current)
        await shown.events.shown()
        await shown.events.tapped(InAppMessageTap(button: shown.item.content.buttons[0]))
        h.presenter.close()
        await h.advance(2)
        XCTAssertEqual(lines(h), ["m1 shown", "m1 clicked primary"])
        XCTAssertEqual(h.opened, [])
    }

    /// A button that only closes is a dismissal, not a click; the report keeps the button's id.
    func testNotNowOnAMessageIsADismissalThatKeepsTheButtonId() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]))
        try await h.start()
        let shown = try XCTUnwrap(h.presenter.current)
        await shown.events.tapped(InAppMessageTap(button: shown.item.content.buttons[1]))
        await h.advance(2)
        XCTAssertEqual(lines(h), ["m1 dismissed secondary close_button"])
        XCTAssertEqual(h.opened, [])
    }

    func testReportsADismissalWithItsReason() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]))
        try await h.start()
        await h.presenter.current?.events.dismissed(.swipe)
        await h.advance(2)
        XCTAssertEqual(lines(h), ["m1 dismissed swipe"])
    }

    func testOpensAnAllowedLink() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]))
        try await h.start(InAppConfiguration(allowedLinkPrefixes: ["shop://"]))
        let shown = try XCTUnwrap(h.presenter.current)
        await shown.events.tapped(InAppMessageTap(button: shown.item.content.buttons[0]))
        XCTAssertEqual(h.opened.map(\.absoluteString), ["shop://sale"])
    }

    func testOnActionIsAskedFirstAndAHandledLinkIsNotOpened() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1", ["content": ["title": "x", "tapAction": ["type": "url", "url": "shop://tap"]]])]))
        let seen = Actions()
        try await h.start(InAppConfiguration(onAction: { action, _ in seen.all.append(action); return .handled },
                                             allowedLinkPrefixes: ["shop://"]))
        await h.presenter.current?.events.tapped(InAppMessageTap())
        await h.advance(2)
        XCTAssertEqual(seen.all, [.url("shop://tap")])
        XCTAssertEqual(h.opened, [])
        XCTAssertEqual(lines(h), ["m1 clicked"])
    }

    func testAButtonThatOnlyClosesIsNotPassedToOnAction() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]))
        let seen = Actions()
        try await h.start(InAppConfiguration(onAction: { action, _ in seen.all.append(action); return .notHandled }))
        let shown = try XCTUnwrap(h.presenter.current)
        await shown.events.tapped(InAppMessageTap(button: shown.item.content.buttons[1]))
        await h.advance(2)
        XCTAssertEqual(seen.all, [])
        XCTAssertEqual(h.opened, [])
        XCTAssertEqual(lines(h), ["m1 dismissed secondary close_button"])
    }

    @MainActor final class Actions { var all: [InAppAction] = [] }

    func testATapOnSomethingWithNoActionIsNotAClick() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1"), rawCard("c1")]))
        var configuration = InAppConfiguration()
        configuration.autoDisplay = false
        try await h.start(configuration)
        let snapshot = await h.inApp.snapshot
        await h.inApp.tap(try XCTUnwrap(snapshot.messages.first))
        await h.inApp.tap(try XCTUnwrap(snapshot.cards.first))
        await h.advance(2)
        XCTAssertEqual(lines(h), ["c1 read"], "A card is read by any tap; nothing was clicked")
        let messages = await h.messageIds
        XCTAssertEqual(messages, ["m1"], "The message is still waiting")
    }

    func testSendsAClickAtOnceBecauseTheLinkMayLeaveTheApp() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]))
        var configuration = InAppConfiguration()
        configuration.autoDisplay = false
        try await h.start(configuration)
        let messages = await h.inApp.snapshot.messages
        let message = try XCTUnwrap(messages.first)
        await h.inApp.tap(message, button: message.content.buttons.first)
        await h.advance(0)
        XCTAssertEqual(lines(h), ["m1 clicked primary"])
    }

    func testATapOnACardMarksItReadAndNotNowOnlyDismissesIt() async throws {
        let h = harness()
        let content: JSONValue = ["title": "Offer", "buttons": [["id": "primary", "label": "Not now", "action": ["type": "dismiss"]]]]
        h.api.answer("feed", feed([rawCard("c1", ["content": content]), rawCard("c2")]))
        try await h.start()
        let cards = await h.inApp.snapshot.cards
        let first = try XCTUnwrap(cards.first { $0.id == "c1" })
        await h.inApp.tap(first, button: first.content.buttons[0])
        let second = try XCTUnwrap(cards.first { $0.id == "c2" })
        await h.inApp.tap(second, button: second.content.buttons[0])
        await h.advance(2)
        XCTAssertEqual(lines(h), ["c1 dismissed primary close_button", "c2 clicked primary", "c2 read"])
        let left = await h.cardIds
        XCTAssertEqual(left, ["c2"])
    }
}
