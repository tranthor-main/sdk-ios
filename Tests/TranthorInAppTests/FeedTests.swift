import Foundation
import XCTest
import TranthorSDK
@testable import TranthorInApp

/// The feed request, cache and etag.
@MainActor
final class FeedTests: InAppTestCase {
    func testPostsTheFeedRequestTheServerExpectsForAnAnonymousCustomer() async throws {
        let h = harness()
        try await h.start()
        let anonymous = await h.sdk.anonymousId
        let request = try XCTUnwrap(h.api.feedRequests.first)
        XCTAssertEqual(request.url, "http://api.test/api/public/apps/in-app/feed")
        XCTAssertEqual(request.headers, ["Authorization": "Basic abc", "Content-Type": "application/json",
                                         "x-tranthor-app-id": "com.example.app"])
        XCTAssertEqual(request.body, ["anonymousId": .string(anonymous), "limit": 50,
                                      "formats": ["modal", "banner", "fullscreen"], "actions": ["url", "dismiss"],
                                      "sdk": ["name": "ios", "version": .string(TranthorSDKVersion.current)], "platform": "ios"])
    }

    func testReturnsMessagesAndCardsPinnedFirstThenNewest() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1"), rawCard("c-old", ["createdAt": "2026-12-01T00:00:00Z"]),
                                   rawCard("c-pinned", ["pinned": true, "createdAt": "2026-11-01T00:00:00Z"]),
                                   rawCard("c-new", ["createdAt": "2026-12-06T00:00:00Z", "read": true])]))
        try await h.start(InAppConfiguration(autoDisplay: false))
        let messages = await h.messageIds, cards = await h.cardIds, unread = await h.inApp.snapshot.unreadCount
        XCTAssertEqual(messages, ["m1"])
        XCTAssertEqual(cards, ["c-pinned", "c-new", "c-old"])
        XCTAssertEqual(unread, 2)
    }

    func testSendsTheEtagBackAndKeepsItsItemsWhenUnchanged() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1")]), feed([], unchanged: true))
        try await h.start(InAppConfiguration(autoDisplay: false))
        let result = await h.inApp.refresh()
        XCTAssertEqual(result, .unchanged)
        XCTAssertEqual(h.api.feedRequests.last?.body["etag"], "W/\"one\"")
        let messages = await h.messageIds
        XCTAssertEqual(messages, ["m1"])
    }

    func testShowsTheCachedFeedAfterARestartOfflineDroppingWhatExpired() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1"), rawCard("c2", ["expiresAt": "2026-12-07T10:01:00Z"])]))
        try await h.start()
        h.clock.jump(120)
        h.api.answer("feed", .offline)
        try await h.relaunch()
        let cards = await h.cardIds
        XCTAssertEqual(cards, ["c1"])
        XCTAssertEqual(h.api.feedRequests.last?.body["etag"], "W/\"one\"")
    }

    func testNeverServesOneCustomersCacheOrEtagToAnother() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1")]), feed([]))
        try await h.start()
        try await h.sdk.reset()
        await h.settle()
        let cards = await h.cardIds
        XCTAssertEqual(cards, [])
        XCTAssertNil(h.api.feedRequests.last?.body["etag"])
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }

    func testReadsADamagedCacheAsCarefullyAsAServedFeed() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1")]))
        try await h.start()
        await h.inApp.shutdown()
        let files = FileManager.default.enumerator(at: h.root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        let cache = try XCTUnwrap(files.first { $0.lastPathComponent == "inapp-state.json" })
        try Data("{ not json".utf8).write(to: cache)
        h.api.answer("feed", .offline)
        try await h.start()
        let cards = await h.cardIds
        XCTAssertEqual(cards, [])
    }

    func testDiscardsAnAnswerThatArrivesAfterTheCustomerChanged() async throws {
        let h = harness()
        h.api.hold()
        h.api.answer("feed", feed([rawCard("old")]), feed([]))
        try await h.start()
        let pending = Task { await h.inApp.refresh() }
        await h.settle()
        try await h.sdk.reset()
        await h.settle()
        h.api.release()
        let result = await pending.value
        await h.settle()
        XCTAssertEqual(result, .skipped(.customerChanged))
        let cards = await h.cardIds
        XCTAssertEqual(cards, [])
    }

    func testTellsObserversAboutChangesForABadge() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1"), rawCard("c2", ["read": true])]))
        try await h.start()
        var updates = await h.inApp.updates().makeAsyncIterator()
        let first = await updates.next()
        XCTAssertEqual(first?.unreadCount, 1)
        await h.inApp.markRead("c1")
        let second = await updates.next()
        XCTAssertEqual(second?.unreadCount, 0)
    }

    func testFetchCardsReadsTheFeedUnlessItWasJustRead() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1")]))
        try await h.start()
        let first = await h.inApp.fetchCards()
        XCTAssertEqual(first.map(\.id), ["c1"])
        XCTAssertEqual(h.api.feedRequests.count, 1)
        h.clock.jump(6)
        _ = await h.inApp.fetchMessages()
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }
}

/// What the app allows travels with each image, so every view that draws it keeps to it.
@MainActor
final class ImageHostTests: InAppTestCase {
    func testEveryImageCarriesTheConfiguredHosts() async throws {
        let h = harness()
        let content: JSONValue = ["title": "A", "image": ["url": "https://cdn.example.com/a.png", "placement": "above"]]
        h.api.answer("feed", feed([rawCard("c1", ["content": content])]))
        var configuration = InAppConfiguration(allowedImageHosts: ["cdn.example.com"])
        try await h.start(configuration)
        var cards = await h.inApp.snapshot.cards
        XCTAssertEqual(cards.first?.content.image?.allowedHosts, ["cdn.example.com"])
        // From the cache too, under whatever the app allows now.
        configuration.allowedImageHosts = ["other.example.com"]
        h.api.answer("feed", .offline)
        try await h.relaunch(configuration)
        cards = await h.inApp.snapshot.cards
        XCTAssertEqual(cards.first?.content.image?.allowedHosts, ["other.example.com"])
    }
}

/// When the SDK fetches.
@MainActor
final class ScheduleTests: InAppTestCase {
    func testFetchesInTheForegroundEveryMinuteAndNeverInTheBackground() async throws {
        let h = harness()
        try await h.start()
        XCTAssertEqual(h.api.feedRequests.count, 1)
        await h.advance(59)
        XCTAssertEqual(h.api.feedRequests.count, 1)
        await h.advance(1)
        XCTAssertEqual(h.api.feedRequests.count, 2)
        await h.inApp.enterBackground()
        await h.advance(600)
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }

    func testStartedInTheBackgroundItFetchesNothing() async throws {
        let h = harness()
        try await h.start(foreground: false)
        try await h.sdk.identify(userId: "u1")
        await h.advance(600)
        XCTAssertEqual(h.api.count, 0)
    }

    func testNeverPollsFasterThan30SecondsAndTheServersLongerWaitWins() async throws {
        let h = harness()
        try await h.start(InAppConfiguration(pollIntervalSeconds: 5))
        h.api.answer("feed", feed([], pollAfter: 5), feed([], pollAfter: 120))
        await h.advance(59)
        XCTAssertEqual(h.api.feedRequests.count, 1, "The server asked for 60")
        await h.advance(1)
        XCTAssertEqual(h.api.feedRequests.count, 2)
        await h.advance(30)
        XCTAssertEqual(h.api.feedRequests.count, 3, "The floor is 30 when the server asks for less")
        await h.advance(119)
        XCTAssertEqual(h.api.feedRequests.count, 3)
        await h.advance(1)
        XCTAssertEqual(h.api.feedRequests.count, 4)
    }

    func testDebouncesAReturnToTheForegroundBy5Seconds() async throws {
        let h = harness()
        try await h.start()
        await h.inApp.enterBackground()
        await h.advance(4)
        await h.inApp.enterForeground()
        await h.settle()
        XCTAssertEqual(h.api.feedRequests.count, 1)
        await h.inApp.enterBackground()
        await h.advance(2)
        await h.inApp.enterForeground()
        await h.settle()
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }

    func testFetchesAfterIdentifyWithTheUsersFeed() async throws {
        let h = harness()
        h.provider = Provider(jwt("a"))
        try await h.start()
        try await h.sdk.identify(userId: "u1")
        await h.settle()
        XCTAssertEqual(h.api.feedRequests.count, 2)
        XCTAssertEqual(h.api.feedRequests.last?.body["userId"], "u1")
        XCTAssertNil(h.api.feedRequests.last?.body["anonymousId"])
        // The same customer identified again straight away: nothing new to ask.
        try await h.sdk.identify(userId: "u1")
        await h.settle()
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }

    func testFetches3SecondsAfterATrackEventWasSentAtMostOnceIn15Seconds() async throws {
        let h = harness()
        try await h.start()
        await h.advance(10)
        try await h.sdk.track(event: "Viewed")
        try await h.sdk.flush()
        await h.advance(2)
        XCTAssertEqual(h.api.feedRequests.count, 1)
        await h.advance(1)
        XCTAssertEqual(h.api.feedRequests.count, 2)
        try await h.sdk.track(event: "Viewed again")
        try await h.sdk.flush()
        await h.advance(14)
        XCTAssertEqual(h.api.feedRequests.count, 2)
        await h.advance(1)
        XCTAssertEqual(h.api.feedRequests.count, 3)
    }

    func testABatchWithoutATrackEventFetchesNothing() async throws {
        let h = harness()
        try await h.start()
        await h.advance(10)
        try await h.sdk.screen(name: "Home")
        try await h.sdk.flush()
        await h.advance(10)
        XCTAssertEqual(h.api.feedRequests.count, 1)
    }

    func testSharesOneRequestBetweenCallersThatAskAtTheSameTime() async throws {
        let h = harness()
        h.api.hold()
        try await h.start()
        let first = Task { await h.inApp.refresh() }
        let second = Task { await h.inApp.refresh() }
        await h.settle()
        h.api.release()
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(h.api.feedRequests.count, 1)
    }

    func testOptingOutStopsFetchingAndForgetsWhatWasCached() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1")]))
        try await h.start()
        try await h.sdk.optOut()
        await h.advance(300)
        let cards = await h.cardIds, refreshed = await h.inApp.refresh()
        XCTAssertEqual(cards, [])
        XCTAssertEqual(refreshed, .skipped(.optedOut))
        XCTAssertEqual(h.api.feedRequests.count, 1)
        try await h.sdk.optIn()
        await h.settle()
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }

    func testDisabledDoesNothing() async throws {
        let h = harness()
        try await h.start(InAppConfiguration(enabled: false))
        await h.advance(300)
        let result = await h.inApp.refresh()
        XCTAssertEqual(result, .skipped(.disabled))
        XCTAssertEqual(h.api.count, 0)
    }

    func testStopsEverythingWhenShutDown() async throws {
        let h = harness()
        try await h.start()
        await h.inApp.shutdown()
        try await h.sdk.identify(userId: "u1")
        await h.advance(600)
        XCTAssertEqual(h.api.count, 1)
    }
}

/// Backoff.
@MainActor
final class BackoffTests: InAppTestCase {
    func testHonoursRetryAfterOn429EvenForARefreshAndAcrossCustomers() async throws {
        let h = harness()
        h.api.answer("feed", answer(429, retryAfter: 300), feed([]))
        try await h.start()
        try await h.sdk.reset()
        await h.settle()
        let skipped = await h.inApp.refresh()
        XCTAssertEqual(skipped, .skipped(.backingOff))
        await h.advance(299)
        XCTAssertEqual(h.api.feedRequests.count, 1)
        await h.advance(1)
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }

    func testOnly404InAppDisabledStopsForAnHourAndDropsTheCache() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1")]), answer(404, code: "in_app_disabled"), feed([]))
        try await h.start()
        let result = await h.inApp.refresh()
        XCTAssertEqual(result, .failed(status: 404, code: "in_app_disabled"))
        let cards = await h.cardIds
        XCTAssertEqual(cards, [])
        await h.advance(3599)
        XCTAssertEqual(h.api.feedRequests.count, 2)
        await h.advance(1)
        XCTAssertEqual(h.api.feedRequests.count, 3)
    }

    func testAnyOther404KeepsTheCacheAndTriesAgainIn5Minutes() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1")]), answer(404), feed([], unchanged: true))
        try await h.start()
        await h.inApp.refresh()
        let cards = await h.cardIds
        XCTAssertEqual(cards, ["c1"])
        await h.advance(299)
        XCTAssertEqual(h.api.feedRequests.count, 2)
        await h.advance(1)
        XCTAssertEqual(h.api.feedRequests.count, 3)
    }

    func testDoublesUpToTenMinutesOn5xxAndNetworkErrorsAndStartsOverAfterSuccess() async throws {
        let h = harness()
        h.api.answer("feed", answer(500), .offline, answer(503), answer(502), answer(500), feed([]), answer(500))
        try await h.start()
        var expected = 1
        for wait in [120.0, 240, 480, 600, 600, 60, 120] {
            await h.advance(wait - 1)
            XCTAssertEqual(h.api.feedRequests.count, expected, "before \(wait)")
            await h.advance(1)
            expected += 1
            XCTAssertEqual(h.api.feedRequests.count, expected, "after \(wait)")
        }
    }
}

/// Identity.
@MainActor
final class IdentityTests: InAppTestCase {
    private func signedIn(_ h: Harness, _ provider: Provider) async throws {
        h.provider = provider
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1")
        try await h.start()
    }

    private func anyFile(_ h: Harness, holds text: String) -> Bool {
        let files = FileManager.default.enumerator(at: h.root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files.contains { (try? String(contentsOf: $0, encoding: .utf8))?.contains(text) ?? false }
    }

    func testOptingOutWhileTheProviderAnswersSendsNothingAndKeepsNoToken() async throws {
        let h = harness()
        let provider = Provider(jwt("late"))
        provider.hold()
        try await signedIn(h, provider)
        XCTAssertEqual(provider.calls, ["u1"])
        try await h.sdk.optOut()
        provider.release()
        await h.settle()
        XCTAssertEqual(h.api.count, 0)
        XCTAssertFalse(anyFile(h, holds: jwt("late")))
    }

    func testResettingWhileTheProviderAnswersKeepsNoTokenForTheUserWhoLeft() async throws {
        let h = harness()
        let provider = Provider(jwt("old", expiresIn: 30), jwt("late"))
        h.provider = provider
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1")
        // Their own events go first: while any are queued the SDK keeps their token.
        try await h.sdk.flush()
        provider.hold()
        try await h.start()
        XCTAssertEqual(provider.calls, ["u1", "u1"])
        try await h.sdk.reset()
        await h.settle()
        provider.release()
        await h.settle()
        XCTAssertFalse(h.api.sent.contains { $0.body["userId"] == "u1" })
        XCTAssertFalse(anyFile(h, holds: jwt("late")))
    }

    func testSendsTheUsersTokenInAHeaderNeverInTheBodyOrInItsOwnFiles() async throws {
        let h = harness()
        let provider = Provider(jwt("secret-token"))
        h.api.answer("feed", feed([rawCard("c1")]))
        try await signedIn(h, provider)
        await h.inApp.markRead("c1")
        await h.advance(2)
        XCTAssertEqual(provider.calls, ["u1"])
        for request in h.api.sent {
            XCTAssertEqual(request.headers["x-tranthor-identity-token"], jwt("secret-token"))
            XCTAssertFalse(String(describing: request.body).contains(jwt("secret-token")))
        }
        let files = FileManager.default.enumerator(at: h.root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        // The core keeps the token in its state file; in-app copies it nowhere.
        for file in files where file.lastPathComponent != "state.json" {
            XCTAssertFalse((try? String(contentsOf: file, encoding: .utf8))?.contains(jwt("secret-token")) ?? false, file.lastPathComponent)
        }
    }

    func testNeverAsksForAKnownCustomersFeedWithoutAToken() async throws {
        let h = harness()
        try await signedIn(h, Provider(nil))
        let result = await h.inApp.refresh()
        XCTAssertEqual(result, .skipped(.identityTokenMissing))
        XCTAssertEqual(h.api.count, 0)
    }

    func testNeverSendsATokenForAnAnonymousCustomer() async throws {
        let h = harness()
        let provider = Provider(jwt("a"))
        h.provider = provider
        try await h.start()
        XCTAssertNil(h.api.feedRequests.first?.headers["x-tranthor-identity-token"])
        XCTAssertEqual(provider.calls, [])
    }

    func testAsksForANewTokenOnceOnExpiryAndRetries() async throws {
        let h = harness()
        let provider = Provider(jwt("old"), jwt("new"))
        h.api.answer("feed", answer(401, code: "identity_token_expired"), feed([rawCard("c1")]))
        try await signedIn(h, provider)
        XCTAssertEqual(h.api.feedRequests.map { $0.headers["x-tranthor-identity-token"] }, [jwt("old"), jwt("new")])
        XCTAssertEqual(provider.calls.count, 2)
        let cards = await h.cardIds
        XCTAssertEqual(cards, ["c1"])
    }

    func testDoesNotLoopWhenTheNewTokenIsRefusedToo() async throws {
        let h = harness()
        h.api.answer("feed", answer(401, code: "identity_token_expired"))
        try await signedIn(h, Provider(jwt("a"), jwt("b"), jwt("c")))
        XCTAssertEqual(h.api.feedRequests.count, 2)
        await h.advance(299)
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }

    func testAsksTheProviderAgainAfterATokenWasRefused() async throws {
        let h = harness()
        h.api.answer("feed", answer(401, code: "identity_token_invalid"), feed([]))
        try await signedIn(h, Provider(jwt("bad"), jwt("good")))
        await h.advance(300)
        XCTAssertEqual(h.api.feedRequests.map { $0.headers["x-tranthor-identity-token"] }, [jwt("bad"), jwt("good")])
    }

    func testRenewsATokenAboutToExpire() async throws {
        let h = harness()
        try await signedIn(h, Provider(jwt("short", expiresIn: 90), jwt("long")))
        await h.advance(60)
        XCTAssertEqual(h.api.feedRequests.map { $0.headers["x-tranthor-identity-token"] }, [jwt("short", expiresIn: 90), jwt("long")])
    }

    private func sentTokens(_ h: Harness) -> [String?] { h.api.feedRequests.map { $0.headers["x-tranthor-identity-token"] } }

    func testSendsATokenGivenToIdentifyWithNoProvider() async throws {
        let h = harness()
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1", identityToken: jwt("given"))
        try await h.start()
        XCTAssertEqual(sentTokens(h), [jwt("given")])
    }

    func testSendsTheAppIdTheSDKWasConfiguredWith() async throws {
        let h = harness()
        h.appId = "com.example.core"
        try await h.start()
        XCTAssertEqual(h.api.feedRequests.first?.headers["x-tranthor-app-id"], "com.example.core")
    }

    func testARefusedTokenIsNotSentAgainAndANewOneIsTriedAtOnce() async throws {
        let h = harness()
        h.api.answer("feed", answer(401, code: "identity_token_invalid"), feed([]))
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1", identityToken: jwt("bad"))
        try await h.start()
        await h.advance(300)
        XCTAssertEqual(sentTokens(h), [jwt("bad")], "No provider, and the only token was refused")
        let result = await h.inApp.refresh()
        XCTAssertEqual(result, .skipped(.identityTokenMissing))
        try await h.sdk.identify(userId: "u1", identityToken: jwt("good"))
        await h.settle()
        XCTAssertEqual(sentTokens(h), [jwt("bad"), jwt("good")])
    }

    func testARefusalThatIsNotAboutTheTokenDoesNotRetireIt() async throws {
        let h = harness()
        h.api.answer("feed", answer(401, code: "invalid_write_key"), feed([]))
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1", identityToken: jwt("given"))
        try await h.start()
        await h.advance(300)
        XCTAssertEqual(sentTokens(h), [jwt("given"), jwt("given")])
    }

    func testANewTokenEndsTheWaitAfterARefusal() async throws {
        let h = harness()
        h.api.answer("feed", answer(403, code: "identity_mismatch"), feed([]))
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1", identityToken: jwt("bad"))
        try await h.start()
        try await h.sdk.identify(userId: "u1", identityToken: jwt("good"))
        await h.settle()
        XCTAssertEqual(sentTokens(h), [jwt("bad"), jwt("good")])
    }

    func testANewCustomerTriesAtOnceAfterThePreviousOneWasRefused() async throws {
        let h = harness()
        h.api.answer("feed", answer(403, code: "identity_mismatch"), feed([]))
        try await signedIn(h, Provider(jwt("a")))
        try await h.sdk.identify(userId: "u2")
        await h.settle()
        XCTAssertEqual(h.api.feedRequests.count, 2)
    }
}
