import Foundation
@_spi(Testing) import TranthorSDK
@testable import TranthorInApp

/// Draws nothing: records what it was asked to show, reports it shown and closes it at once.
@MainActor
final class ScriptedPresenter: InAppPresenting {
    private(set) var displayed: [(id: String, atMs: Double)] = []
    func present(_ item: InAppItem, events: InAppPresentationEvents) async -> InAppPresentation {
        displayed.append((item.id, now()))
        await events.shown()
        return .closed
    }
    func dismiss() {}
}

/// The in-app half of the adapter (suite 1.7.0): drives the real `TranthorInApp` against the mock. It starts as the
/// SDK's own visitor and not in the foreground, so nothing is fetched or sent unless a step asks for it; a scenario
/// with `config.inApp.foreground` relies on the SDK's own fetching and report timers instead.
@MainActor
final class InAppAdapter {
    private let app: TranthorInApp
    private let presenter: ScriptedPresenter?
    private let openedBox: OpenedBox
    /// Every item the SDK has served, so a tap can still name one it has since consumed.
    private var seen: [String: InAppItem] = [:]

    var displayed: [(id: String, atMs: Double)] { presenter?.displayed ?? [] }

    init(sdk: TranthorSDK, settings: J?) async {
        var configuration = InAppConfiguration(
            minimumIntervalSeconds: settings?["display"]?["minimumIntervalSeconds"]?.number ?? 30,
            allowedLinkPrefixes: (settings?["allowedLinkPrefixes"]?.array ?? []).compactMap(\.string))
        switch settings?["onAction"]?.string {
        case "handled": configuration.onAction = { _, _ in .handled }
        case "notHandled": configuration.onAction = { _, _ in .notHandled }
        default: break
        }
        let presenter = settings?["display"] == nil ? nil : ScriptedPresenter()
        self.presenter = presenter
        let box = OpenedBox()
        openedBox = box
        app = await TranthorInApp(configuration: configuration, sdk: sdk, transport: InAppURLSessionTransport(), clock: .live,
                                  presenter: presenter, foreground: settings?["foreground"]?.bool ?? false,
                                  opener: { url in box.append(url.absoluteString) })
    }

    var openedLinks: [String] { openedBox.snapshot }

    func refresh() async {
        _ = await app.refresh()
        await remember()
    }
    func flush() async { await app.flushReports() }
    func report(_ itemId: String, type: String, buttonId: String?, reason: String?) async throws {
        guard let type = InAppReportType(rawValue: type) else { throw CheckFailure("Unknown report type \(type)") }
        let reason = try reason.map { text -> InAppDismissReason in
            guard let value = InAppDismissReason(rawValue: text) else { throw CheckFailure("Unknown dismiss reason \(text)") }
            return value
        }
        await app.report(itemId, type, buttonId: buttonId, reason: reason)
    }
    func tap(_ itemId: String, buttonId: String?) async throws {
        await remember()
        guard let item = seen[itemId] else { throw CheckFailure("inAppTap: the SDK never served \(itemId)") }
        var button: InAppButton?
        if let buttonId {
            // A button the item does not hold does nothing.
            guard let found = item.content.buttons.first(where: { $0.id == buttonId }) else { return }
            button = found
        }
        await app.tap(item, button: button)
    }
    func lists() async -> (messages: [String], cards: [String], unreadCount: Int) {
        let snapshot = await app.snapshot
        return (snapshot.messages.map(\.id), snapshot.cards.map(\.id), snapshot.unreadCount)
    }
    func close() async { await app.shutdown() }

    private func remember() async {
        let snapshot = await app.snapshot
        for item in snapshot.messages + snapshot.cards where seen[item.id] == nil { seen[item.id] = item }
    }
}

/// The links the SDK opened itself. The opener runs on the main actor; a lock keeps the box `Sendable`.
final class OpenedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func append(_ link: String) { lock.withLock { entries.append(link) } }
    var snapshot: [String] { lock.withLock { entries } }
}

// MARK: - What holds for every in-app request

private let isoTimestamp = try! NSRegularExpression(pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$")

func isISO8601(_ text: String) -> Bool {
    guard isoTimestamp.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return false }
    let plain = ISO8601DateFormatter()
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return plain.date(from: text) != nil || fractional.date(from: text) != nil
}

/// A report as the server hears it, keyed by item and type: sent again, it must be the same report.
struct SentReport: Equatable { let eventId: String; let at: String; var buttonId: String?; var reason: String? }

/// Checks one recorded in-app request against the rules every scenario shares.
func checkInAppRequest(_ request: J, writeKey: String, platform: String, tokens: [String: String], sent: inout [String: SentReport]) throws {
    let index = Int(request["index"]?.number ?? -1)
    let label = "in-app request \(index)"
    let route = request["route"]?.string ?? ""
    try require(request["method"]?.string == "POST", "\(label): method")
    try require(request["path"]?.string == "/api/public/apps/in-app/\(route)", "\(label): path")
    try require(request["headers"]?["authorization"]?.string == writeKey, "\(label): authorization")
    let media = request["headers"]?["content-type"]?.string?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
    try require(media == "application/json", "\(label): content-type")
    guard let body = request["body"], body.object != nil else { throw CheckFailure("\(label): body") }
    try require(body["platform"]?.string == platform, "\(label): platform \(String(describing: body["platform"])), expected \(platform)")
    let ids = ["userId", "anonymousId"].filter { body[$0] != nil }
    try require(ids.count == 1 && !(body[ids[0]]?.string ?? "").isEmpty, "\(label): exactly one of userId and anonymousId")
    try require((request["headers"]?["x-tranthor-identity-token"] != nil) == (ids.first == "userId"),
                "\(label): a signed-in customer, and only one, needs a token")
    let text = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
    for token in tokens.values { try require(!text.contains(token), "\(label): an identity token is inside the body") }
    try require(!text.contains("pushPermission"), "\(label): pushPermission is not sent")
    guard route == "events" else { return }
    guard let events = body["events"]?.array, !events.isEmpty, events.count <= 100 else { throw CheckFailure("\(label): 1 to 100 events") }
    for event in events {
        guard let eventId = event["eventId"]?.string, !eventId.isEmpty else { throw CheckFailure("\(label): eventId") }
        guard let at = event["at"]?.string, isISO8601(at) else { throw CheckFailure("\(label): at") }
        guard let itemId = event["itemId"]?.string, !itemId.isEmpty,
              let type = event["type"]?.string, InAppReportType(rawValue: type) != nil else { throw CheckFailure("\(label): itemId/type") }
        let key = "\(itemId) \(type)"
        let report = SentReport(eventId: eventId, at: at, buttonId: event["buttonId"]?.string, reason: event["reason"]?.string)
        if let earlier = sent[key] { try require(earlier == report, "\(label): \(key) sent again is the same report") }
        else {
            try require(!sent.values.contains { $0.eventId == eventId }, "\(label): distinct reports need distinct eventIds")
            sent[key] = report
        }
    }
}

private func reportOf(_ event: J) -> J {
    var map: [String: J] = [:]
    for key in ["itemId", "type", "buttonId", "reason"] { map[key] = event[key] }
    return .object(map)
}

private func matchInApp(_ request: J, _ expected: J, tokens: [String: String]) throws {
    try require(request["route"] == expected["route"], "route \(String(describing: request["route"])), expected \(String(describing: expected["route"]))")
    for (key, value) in expected["body"]?.object ?? [:] {
        try require(request["body"]?[key] == value, "body.\(key): expected \(value), got \(String(describing: request["body"]?[key]))")
    }
    for (name, value) in expected["headers"]?.object ?? [:] {
        try require(request["headers"]?[name] == value, "headers.\(name)")
    }
    if let ref = expected["identityToken"]?.string {
        guard let token = tokens[ref] else { throw CheckFailure("token \(ref) was never minted") }
        try require(request["headers"]?["x-tranthor-identity-token"]?.string == token, "identity token \(ref)")
    }
    if let events = expected["events"]?.array {
        let actual = (request["body"]?["events"]?.array ?? []).map(reportOf)
        try require(actual == events.map(reportOf), "events \(actual), expected \(events.map(reportOf))")
    }
}

/// Checks one `assertInApp`: the recorded requests, then what the SDK serves, opened and drew.
@MainActor
func verifyInApp(_ expect: J, requests: [J], adapter: InAppAdapter, writeKey: String, platform: String,
                 tokens: [String: String], providerCalls: [String]) async throws {
    let expectedRequests = expect["requests"]?.array ?? []
    let routes = requests.map { $0["route"]?.string ?? "?" }.joined(separator: ",")
    try require(requests.count == expectedRequests.count, "in-app request count \(requests.count) (got \(routes)), expected \(expectedRequests.count)")
    var sent: [String: SentReport] = [:]
    for request in requests { try checkInAppRequest(request, writeKey: writeKey, platform: platform, tokens: tokens, sent: &sent) }
    if expect["unordered"]?.bool == true {
        var left = requests
        for expected in expectedRequests {
            guard let at = left.firstIndex(where: { $0["route"] == expected["route"] }) else {
                throw CheckFailure("no \(expected["route"]?.string ?? "?") request")
            }
            try matchInApp(left.remove(at: at), expected, tokens: tokens)
        }
    } else {
        for (request, expected) in zip(requests, expectedRequests) { try matchInApp(request, expected, tokens: tokens) }
    }
    let lists = await adapter.lists()
    if let messages = expect["messages"]?.array { try require(lists.messages.map(J.string) == messages, "messages \(lists.messages)") }
    if let cards = expect["cards"]?.array { try require(lists.cards.map(J.string) == cards, "cards \(lists.cards)") }
    if let unread = expect["unreadCount"]?.number { try require(Double(lists.unreadCount) == unread, "unreadCount \(lists.unreadCount)") }
    if let opened = expect["opened"]?.array { try require(adapter.openedLinks.map(J.string) == opened, "opened links \(adapter.openedLinks)") }
    if let displayed = expect["displayed"]?.array {
        try require(adapter.displayed.map { J.string($0.id) } == displayed, "displayed \(adapter.displayed.map(\.id))")
    }
    if let gap = expect["displayGapMinMs"]?.number {
        let shown = adapter.displayed
        for index in shown.indices.dropFirst() {
            let delta = shown[index].atMs - shown[index - 1].atMs
            try require(delta >= gap, "display gap \(delta)ms under \(gap)ms")
        }
    }
    if let calls = expect["providerCalls"]?.array { try require(providerCalls.map(J.string) == calls, "identity provider calls \(providerCalls)") }
}
