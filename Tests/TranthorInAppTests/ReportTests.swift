import Foundation
import XCTest
import TranthorSDK
@testable import TranthorInApp

/// The report queue.
@MainActor
final class ReportTests: InAppTestCase {
    private let manual = InAppConfiguration(autoDisplay: false)

    private func events(_ request: Sent?) -> [JSONValue] { request?.body["events"]?.array ?? [] }

    func testBatchesReportsWithAnIdAndATimeAndSendsThemASecondLater() async throws {
        let h = harness()
        try await h.start(manual)
        let anonymous = await h.sdk.anonymousId
        await h.inApp.report("m1", .shown)
        await h.inApp.report("m1", .clicked, buttonId: "primary")
        await h.inApp.report("m2", .dismissed, reason: .closeButton)
        XCTAssertEqual(h.api.eventRequests.count, 0)
        await h.advance(1)
        let request = try XCTUnwrap(h.api.eventRequests.first)
        XCTAssertEqual(request.url, "http://api.test/api/public/apps/in-app/events")
        XCTAssertEqual(request.body["anonymousId"], .string(anonymous))
        XCTAssertEqual(events(request), [
            ["eventId": "event-1", "itemId": "m1", "type": "shown", "at": "2026-12-07T10:00:00.000Z"],
            ["eventId": "event-2", "itemId": "m1", "type": "clicked", "at": "2026-12-07T10:00:00.000Z", "buttonId": "primary"],
            ["eventId": "event-3", "itemId": "m2", "type": "dismissed", "at": "2026-12-07T10:00:00.000Z", "reason": "close_button"]])
        let pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0)
    }

    func testEveryReportRequestNamesThePlatform() async throws {
        let h = harness()
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        await h.advance(1)
        XCTAssertEqual(h.api.eventRequests.first?.body["platform"], "ios")
    }

    func testReportsEachThingOncePerItemAndIgnoresNoItem() async throws {
        let h = harness()
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        await h.inApp.report("m1", .shown)
        await h.inApp.report("", .shown)
        let pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 1)
    }

    func testDoesNotShowAConsumedMessageAgainThoughTheServerStillSendsItEvenAfterARestart() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1"), rawItem("m2"), rawCard("c1"), rawCard("c2")]))
        h.api.answer("events", answer(404))
        try await h.start(manual)
        await h.inApp.reportShown("m1")
        await h.inApp.reportShown("c1")
        await h.inApp.dismiss("c2")
        let messages = await h.messageIds, cards = await h.cardIds
        XCTAssertEqual(messages, ["m2"])
        XCTAssertEqual(cards, ["c1"], "A shown card stays until dismissed")
        try await h.relaunch(manual)
        let later = await h.messageIds, laterCards = await h.cardIds
        XCTAssertEqual(later, ["m2"])
        XCTAssertEqual(laterCards, ["c1"])
    }

    /// A plain 404 is a 4xx like any other: the batch is dropped, not kept for a server that may take it later.
    func testRemovesTheBatchOnAPlain404AndSendsTheNextOneWithoutWaiting() async throws {
        let h = harness()
        h.api.answer("events", answer(404))
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        await h.advance(1)
        var pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0)
        XCTAssertEqual(h.api.eventRequests.count, 1)
        h.api.answer("events", .reply(InAppResponse(status: 200)))
        await h.inApp.report("m2", .shown)
        await h.advance(1)
        pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0)
        XCTAssertEqual(h.api.eventRequests.count, 2, "No wait after a 404")
        XCTAssertEqual(events(h.api.eventRequests.last).map { $0["itemId"]?.string }, ["m2"], "The dropped report is not sent again")
    }

    func testRemovesTheBatchOn200AndOnA4xxThatWillNotChange() async throws {
        for status in [200, 400, 401, 403, 404, 410, 413] {
            let h = harness()
            h.api.answer("events", answer(status))
            try await h.start(manual)
            await h.inApp.report("m1", .shown)
            await h.advance(1)
            let pending = await h.inApp.pendingReportCount
            XCTAssertEqual(pending, 0, "\(status)")
        }
    }

    func testRemovesTheBatchWhenInAppIsOff() async throws {
        let h = harness()
        h.api.answer("events", answer(404, code: "in_app_disabled"))
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        await h.advance(1)
        let pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0)
    }

    func testKeepsTheBatchOnARetryableAnswerAndSendsItAgain() async throws {
        for status in [408, 425, 429, 500, 503] {
            let h = harness()
            h.api.answer("events", answer(status), .reply(InAppResponse(status: 200)))
            try await h.start(manual)
            await h.inApp.report("m1", .shown)
            await h.advance(1)
            var pending = await h.inApp.pendingReportCount
            XCTAssertEqual(pending, 1, "\(status)")
            await h.advance(60)
            pending = await h.inApp.pendingReportCount
            XCTAssertEqual(pending, 0, "\(status)")
        }
    }

    func testHoldsReportsWhileTheAppKeepsHandingBackAnExpiredToken() async throws {
        let h = harness()
        h.provider = Provider(jwt("stale"))
        var configuration = InAppConfiguration()
        configuration.autoDisplay = false
        h.api.answer("events", answer(401, code: "identity_token_expired"))
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1")
        try await h.start(configuration)
        await h.inApp.report("m1", .shown)
        await h.advance(1)
        var pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 1)
        h.api.answer("events", .reply(InAppResponse(status: 200)))
        await h.advance(120)
        pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0)
    }

    func testAShutDownClientLeavesTheStoredQueueAlone() async throws {
        let h = harness()
        try await h.start(manual)
        h.api.hold()
        await h.inApp.report("m1", .shown)
        await h.advance(1)
        XCTAssertEqual(h.api.eventRequests.count, 1)
        await h.inApp.shutdown()
        h.api.release()
        await h.settle()
        var pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 1, "A newer client owns the file now")
        try await h.relaunch(manual)
        pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 1, "The report is still on disk for the next client")
    }

    func testHonoursRetryAfterBeforeSendingAgain() async throws {
        let h = harness()
        h.api.answer("events", answer(429, retryAfter: 300), .reply(InAppResponse(status: 200)))
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        await h.advance(1)
        await h.inApp.report("m2", .shown)
        await h.advance(298)
        XCTAssertEqual(h.api.eventRequests.count, 1)
        await h.advance(2)
        XCTAssertEqual(events(h.api.eventRequests.last).count, 2)
    }

    func testKeepsReportsMadeOfflineAcrossARestart() async throws {
        let h = harness()
        h.api.answer("events", .offline)
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        try await h.relaunch(manual)
        h.api.answer("events", .reply(InAppResponse(status: 200)))
        await h.inApp.flushReports()
        XCTAssertEqual(events(h.api.eventRequests.last).map { $0["itemId"] }, ["m1"])
    }

    func testKeepsAtMost500ReportsAndNoneOlderThan7DaysAndSends100AtATime() async throws {
        let h = harness()
        h.api.answer("events", .offline)
        try await h.start(manual)
        await h.inApp.report("old", .shown)
        h.clock.jump(8 * 86400)
        for index in 0..<20 { await h.inApp.report("m\(index)", .shown) }
        var pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 20, "The report older than 7 days went, well under the 500")
        for index in 20..<520 { await h.inApp.report("m\(index)", .shown) }
        pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 500)
        h.api.answer("events", .reply(InAppResponse(status: 200)))
        h.clock.jump(700)
        await h.inApp.flushReports()
        let batches = h.api.eventRequests.suffix(5).map { events($0).count }
        XCTAssertEqual(batches, [100, 100, 100, 100, 100])
        XCTAssertEqual(events(h.api.eventRequests.suffix(5).first).first?["itemId"], "m20", "The oldest went first")
        pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0)
    }

    func testKeepsAKnownCustomersReportsWhileThereIsNoToken() async throws {
        let h = harness()
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1")
        try await h.start(InAppConfiguration(autoDisplay: false))
        await h.inApp.report("m1", .shown)
        await h.advance(2)
        let pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 1)
        XCTAssertEqual(h.api.count, 0)
    }

    func testClearsThePreviousUsersReportsAndMarksOnResetAndOnADifferentUser() async throws {
        for change in ["reset", "other"] {
            let h = harness()
            h.provider = Provider(jwt("a"))
            var configuration = InAppConfiguration()
            configuration.autoDisplay = false
            h.api.answer("events", .offline)
            try await h.startSDK()
            try await h.sdk.identify(userId: "u1")
            try await h.start(configuration)
            await h.inApp.report("m1", .shown)
            if change == "reset" { try await h.sdk.reset() } else { try await h.sdk.identify(userId: "u2") }
            await h.settle()
            let pending = await h.inApp.pendingReportCount
            XCTAssertEqual(pending, 0, change)
        }
    }

    func testDropsTheLoggedOutUsersReportsEvenWhenTheResetWasMissed() async throws {
        let h = harness()
        h.provider = Provider(jwt("a"))
        var configuration = InAppConfiguration()
        configuration.autoDisplay = false
        h.api.answer("events", .offline)
        try await h.startSDK()
        try await h.sdk.identify(userId: "u1")
        try await h.start(configuration)
        await h.inApp.report("m1", .shown)
        await h.inApp.shutdown()
        try await h.sdk.reset()
        try await h.start(configuration)
        let pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0)
    }

    func testStillSendsAnAnonymousVisitorsReportsAfterTheySignInWithoutAToken() async throws {
        let h = harness()
        h.api.answer("events", .offline)
        h.provider = Provider(jwt("a"))
        var configuration = InAppConfiguration()
        configuration.autoDisplay = false
        try await h.start(configuration)
        let anonymous = await h.sdk.anonymousId
        await h.inApp.report("m1", .shown)
        try await h.sdk.identify(userId: "u1")
        await h.settle()
        h.api.answer("events", .reply(InAppResponse(status: 200)))
        h.clock.jump(700)
        await h.inApp.flushReports()
        XCTAssertEqual(h.api.eventRequests.last?.body["anonymousId"], .string(anonymous))
        XCTAssertNil(h.api.eventRequests.last?.headers["x-tranthor-identity-token"])
    }

    func testAReportMadeRightAfterIdentifyBelongsToTheNewCustomer() async throws {
        let h = harness()
        h.provider = Provider(jwt("a"))
        var configuration = InAppConfiguration()
        configuration.autoDisplay = false
        try await h.start(configuration)
        try await h.sdk.identify(userId: "u1")
        await h.inApp.report("m1", .shown)
        await h.advance(1)
        XCTAssertEqual(h.api.eventRequests.last?.body["userId"], "u1")
    }

    func testReportsRemovedWhileTheFileCannotBeReadAreGoneOnceItCan() async throws {
        let h = harness()
        h.api.answer("events", .offline)
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        let file = try h.inAppFile("inapp-reports.json")
        try h.lock(file, true)
        try await h.relaunch(manual)
        try await h.sdk.optOut()
        await h.settle()
        try await h.sdk.optIn()
        await h.settle()
        try h.lock(file, false)
        await h.inApp.report("m2", .shown)
        await h.settle()
        h.api.answer("events", .reply(InAppResponse(status: 200)))
        h.clock.jump(700)
        await h.inApp.flushReports()
        XCTAssertEqual(events(h.api.eventRequests.last).map { $0["itemId"] }, ["m2"], "m1 was discarded by the opt-out")
    }

    func testAnUnreadableStateFileIsNotWrittenOverAndItsMarksComeBack() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawItem("m1"), rawItem("m2")]))
        try await h.start(manual)
        await h.inApp.reportShown("m1")
        let file = try h.inAppFile("inapp-state.json")
        try h.lock(file, true)
        try await h.relaunch(manual)
        await h.inApp.reportShown("m2")
        try h.lock(file, false)
        try await h.relaunch(manual)
        let messages = await h.messageIds
        XCTAssertEqual(messages, ["m2"], "m1 is still marked shown; what the locked launch recorded was only in memory")
    }

    func testAnOptOutFollowedAtOnceByAnOptInStillWipesTheFeedMarksAndReports() async throws {
        let h = harness()
        h.api.answer("feed", feed([rawCard("c1"), rawItem("m1")]))
        h.api.answer("events", .offline)
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        let before = await h.inApp.pendingReportCount
        let cardsBefore = await h.cardIds
        XCTAssertEqual(before, 1)
        XCTAssertEqual(cardsBefore, ["c1"])
        // The new feed request waits, so only what the wipe left can be seen.
        h.api.hold()
        try await h.sdk.optOutThenOptInInOneStep()
        await h.settle()
        let pending = await h.inApp.pendingReportCount
        let cards = await h.cardIds, messages = await h.messageIds
        XCTAssertEqual(pending, 0)
        XCTAssertEqual(cards, [])
        XCTAssertEqual(messages, [])
        let state = try String(contentsOf: h.inAppFile("inapp-state.json"), encoding: .utf8)
        XCTAssertFalse(state.contains("c1"), "the held feed is gone from disk")
        XCTAssertFalse(state.contains("m1"), "the done-marks are gone from disk")
        h.api.release()
    }

    /// A launch that left a feed, a done-mark and a queued report on disk.
    private func leaveDataBehind(_ h: Harness) async throws {
        h.api.answer("feed", feed([rawCard("c1"), rawItem("m1")]))
        h.api.answer("events", .offline)
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        let pending = await h.inApp.pendingReportCount
        let cards = await h.cardIds
        XCTAssertEqual(pending, 1)
        XCTAssertEqual(cards, ["c1"])
    }

    private func assertWiped(_ h: Harness, line: UInt = #line) async throws {
        let pending = await h.inApp.pendingReportCount
        let cards = await h.cardIds, messages = await h.messageIds
        XCTAssertEqual(pending, 0, line: line)
        XCTAssertEqual(cards, [], line: line)
        XCTAssertEqual(messages, [], line: line)
        let state = (try? String(contentsOf: h.inAppFile("inapp-state.json"), encoding: .utf8)) ?? ""
        XCTAssertFalse(state.contains("c1") || state.contains("m1"), "the held feed and done-marks are gone from disk", line: line)
    }

    func testAnOptOutAndOptInBeforeTheClientStartsStillWipesWhatTheLastLaunchLeft() async throws {
        let h = harness()
        try await leaveDataBehind(h)
        await h.inApp.shutdown()
        try await h.sdk.optOut()
        try await h.sdk.optIn()
        h.api.hold()
        try await h.start(manual)
        try await assertWiped(h)
        h.api.release()
    }

    func testAnOptOutAndOptInInALaterLaunchBeforeTheClientStartsStillWipes() async throws {
        let h = harness()
        try await leaveDataBehind(h)
        await h.inApp.shutdown()
        await h.sdk.shutdown()
        try await h.startSDK()
        try await h.sdk.optOut()
        try await h.sdk.optIn()
        h.api.hold()
        try await h.start(manual)
        try await assertWiped(h)
        h.api.release()
    }

    func testALaunchWithoutTheOptOutCountFileKeepsWhatWasHeld() async throws {
        let h = harness()
        try await leaveDataBehind(h)
        // An install from before the count existed has no such file.
        let found = FileManager.default.enumerator(at: h.root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .first { $0.lastPathComponent == "optouts.json" }
        if let found { try FileManager.default.removeItem(at: found) }
        await h.inApp.shutdown()
        await h.sdk.shutdown()
        // What an earlier build wrote: the same state file without the count.
        let stateFile = try h.inAppFile("inapp-state.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: stateFile)) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "optOuts"), "the first client recorded the count")
        try JSONSerialization.data(withJSONObject: object).write(to: stateFile)
        h.api.hold()
        try await h.startSDK()
        try await h.start(manual)
        let cards = await h.cardIds
        let pending = await h.inApp.pendingReportCount
        XCTAssertEqual(cards, ["c1"])
        XCTAssertEqual(pending, 1)
        h.api.release()
    }

    func testADamagedOptOutCountFileDoesNotStopTheSDKAndTheDifferenceWipes() async throws {
        let h = harness()
        try await leaveDataBehind(h)
        try await h.sdk.optOut()
        try await h.sdk.optIn()
        await h.settle()
        let cards = await h.cardIds
        XCTAssertEqual(cards, ["c1"], "the feed was fetched again after the opt-in")
        await h.inApp.shutdown()
        await h.sdk.shutdown()
        try Data("not json".utf8).write(to: h.inAppFile("optouts.json"))
        h.api.hold()
        try await h.startSDK()
        try await h.start(manual)
        let after = await h.cardIds
        XCTAssertEqual(after, [], "the count it saw is not the count it finds, so what was held is gone")
        h.api.release()
    }

    func testOptingOutDiscardsWaitingReportsAndRecordsNone() async throws {
        let h = harness()
        h.api.answer("events", .offline)
        try await h.start(manual)
        await h.inApp.report("m1", .shown)
        try await h.sdk.optOut()
        await h.inApp.report("m2", .shown)
        await h.settle()
        let pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0)
    }
}

extension TranthorSDK {
    /// Both calls in one actor job, so nothing can read the identity between them: what an app that opts out and in
    /// again straight away looks like to a listener that is a moment slow.
    func optOutThenOptInInOneStep() async throws {
        try await optOut()
        try optIn()
    }
}
