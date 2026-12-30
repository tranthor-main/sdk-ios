import Foundation
import XCTest
@testable import TranthorInApp
@testable import TranthorSDK

/// Time moves only when a test says so.
final class ManualClock: @unchecked Sendable {
    private struct Sleeper { let deadline: Date; let continuation: CheckedContinuation<Void, any Error> }
    private let lock = NSLock()
    private var current = testNow
    private var sleepers: [Int: Sleeper] = [:]
    private var cancelled: Set<Int> = []
    private var next = 0

    var now: Date { lock.withLock { current } }
    var sleeperCount: Int { lock.withLock { sleepers.count } }
    var registrations: Int { lock.withLock { next } }
    var clock: InAppClock { InAppClock(now: { self.now }, sleep: { try await self.sleep($0) }) }
    /// Moves time without waking anything, as a phone that was off.
    func jump(_ seconds: Double) { lock.withLock { current += seconds } }

    private func sleep(_ seconds: Double) async throws {
        let id = lock.withLock { next += 1; return next }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let isCancelled = lock.withLock { () -> Bool in
                    if cancelled.contains(id) { return true }
                    sleepers[id] = Sleeper(deadline: current + max(0, seconds), continuation: continuation)
                    return false
                }
                if isCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = lock.withLock { () -> Sleeper? in
                cancelled.insert(id)
                return sleepers.removeValue(forKey: id)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Wakes every sleeper that falls due within `seconds`, in order, letting each finish its work.
    @MainActor
    func advance(_ seconds: Double, settle: @MainActor () async -> Void) async {
        let target = lock.withLock { current + seconds }
        await settle()
        while true {
            let due = lock.withLock { () -> Sleeper? in
                // Sleepers due at the same moment wake in the order they went to sleep.
                guard let entry = sleepers.filter({ $0.value.deadline <= target }).min(by: { lhs, rhs in
                    lhs.value.deadline == rhs.value.deadline ? lhs.key < rhs.key : lhs.value.deadline < rhs.value.deadline
                }) else { return nil }
                current = max(current, entry.value.deadline)
                return sleepers.removeValue(forKey: entry.key)
            }
            guard let due else { break }
            due.continuation.resume()
            await settle()
        }
        lock.withLock { current = target }
        await settle()
    }
}

struct Sent: Sendable {
    let url: String
    let headers: [String: String]
    let body: JSONValue
}

enum Answer: Sendable {
    case reply(InAppResponse)
    case offline
}

func feed(_ items: [JSONValue], etag: String = "W/\"one\"", unchanged: Bool = false, pollAfter: Int = 60) -> Answer {
    .reply(InAppResponse(status: 200, body: ["etag": .string(etag), "unchanged": .bool(unchanged),
                                             "pollAfterSeconds": .number(Double(pollAfter)), "items": .array(items)]))
}

func answer(_ status: Int, code: String? = nil, retryAfter: Double? = nil) -> Answer {
    .reply(InAppResponse(status: status, body: code.map { ["code": .string($0)] } ?? ["message": "x"], retryAfter: retryAfter))
}

/// Answers the feed and events routes from two queues; the last answer repeats.
final class FakeAPI: InAppTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [Sent] = []
    private var answers: [String: [Answer]] = ["feed": [feed([])], "events": [.reply(InAppResponse(status: 200))]]
    private var held: [CheckedContinuation<Void, Never>] = []
    private var holding = false

    var sent: [Sent] { lock.withLock { log } }
    var count: Int { lock.withLock { log.count } }
    var feedRequests: [Sent] { sent.filter { $0.url.hasSuffix("/feed") } }
    var eventRequests: [Sent] { sent.filter { $0.url.hasSuffix("/events") } }
    func answer(_ route: String, _ next: Answer...) { lock.withLock { answers[route] = next } }
    /// Requests from now on wait for `release()`.
    func hold() { lock.withLock { holding = true } }
    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holding = false
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }

    func post(_ request: InAppRequest) async throws -> InAppResponse {
        let route = request.url.lastPathComponent
        let body = (try? JSONDecoder().decode(JSONValue.self, from: request.body)) ?? .null
        let next = lock.withLock { () -> Answer in
            log.append(Sent(url: request.url.absoluteString, headers: request.headers, body: body))
            var queue = answers[route] ?? []
            let first = queue.count > 1 ? queue.removeFirst() : queue[0]
            answers[route] = queue
            return first
        }
        await withCheckedContinuation { continuation in
            let waits = lock.withLock { () -> Bool in
                if holding { held.append(continuation) }
                return holding
            }
            if !waits { continuation.resume() }
        }
        switch next {
        case .reply(let response): return response
        case .offline: throw URLError(.notConnectedToInternet)
        }
    }
}

/// The events SDK's own transport: accepts everything.
private final class Accepting: SDKTransport {
    func send(_ batch: [[String: JSONValue]]) async throws {}
    func shutdown() {}
}

/// A message "on screen" until the test closes it.
@MainActor
final class FakePresenter: InAppPresenting {
    struct Shown { let item: InAppItem; let events: InAppPresentationEvents }
    var presented: [Shown] = []
    var dismissals = 0
    var immediate: InAppPresentation?
    nonisolated(unsafe) var drawsHTML = false
    private var waiting: CheckedContinuation<InAppPresentation, Never>?
    var ids: [String] { presented.map(\.item.id) }
    var current: Shown? { presented.last }

    func present(_ item: InAppItem, events: InAppPresentationEvents) async -> InAppPresentation {
        presented.append(Shown(item: item, events: events))
        if let immediate { return immediate }
        return await withCheckedContinuation { waiting = $0 }
    }
    func close(_ result: InAppPresentation = .closed) {
        waiting?.resume(returning: result)
        waiting = nil
    }
    func dismiss() {
        dismissals += 1
        close()
    }
}

/// An SDK, an in-app client, a fake API and a clock, all on one temporary folder.
@MainActor
final class Harness {
    let root: URL
    let api = FakeAPI()
    let clock = ManualClock()
    let presenter = FakePresenter()
    var sdk: TranthorSDK!
    var inApp: TranthorInApp!
    var opened: [URL] = []
    /// The core's identity options: in-app takes both from the SDK it is given.
    var provider: Provider?
    var appId = "com.example.app"
    private var ids = Counter()

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> String { lock.withLock { value += 1; return "event-\(value)" } }
    }

    init() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tranthor-inapp-" + UUID().uuidString)
    }

    func startSDK(writeKey: String = "Basic abc", host: String = "http://api.test") async throws {
        let clock = clock
        sdk = try await TranthorSDK(configuration: Configuration(writeKey: writeKey, host: host, batchSize: 100,
            flushIntervalMs: 3_600_000, automaticContext: false, storageNamespace: "inapp", storageDirectory: root,
            identityTokenProvider: provider?.provide, appId: appId),
            transport: Accepting(), sleep: { _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) },
            now: { clock.now.timeIntervalSince1970 * 1000 })
    }

    @discardableResult
    func start(_ configuration: InAppConfiguration = InAppConfiguration(),
               foreground: Bool = true) async throws -> TranthorInApp {
        if sdk == nil { try await startSDK() }
        let counter = ids
        inApp = await TranthorInApp(configuration: configuration, sdk: sdk, transport: api, clock: clock.clock,
                                    presenter: presenter, foreground: foreground, uuid: { counter.next() },
                                    opener: { [weak self] url in self?.opened.append(url) })
        await settle()
        return inApp
    }

    /// A new process on the same disk.
    func relaunch(_ configuration: InAppConfiguration = InAppConfiguration(),
                  foreground: Bool = true) async throws {
        await inApp?.shutdown()
        await sdk?.shutdown()
        sdk = nil
        try await start(configuration, foreground: foreground)
    }

    func settle() async {
        var previous = (-1, -1, -1, -1)
        var quiet = 0
        // A busy simulator can take a while between a request going out and its answer being handled.
        while quiet < 15 {
            for _ in 0..<20 { await Task.yield() }
            try? await Task.sleep(nanoseconds: 2_000_000)
            let state = (api.count, clock.registrations, presenter.presented.count, await inApp?.pendingReportCount ?? 0)
            if state == previous { quiet += 1 } else { quiet = 0; previous = state }
        }
    }

    func advance(_ seconds: Double) async { await clock.advance(seconds, settle: { await self.settle() }) }

    func stop() async {
        await inApp?.shutdown()
        await sdk?.shutdown()
        try? FileManager.default.removeItem(at: root)
    }

    /// One of the in-app files of this harness, by name.
    func inAppFile(_ name: String) throws -> URL {
        let found = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.lastPathComponent == name }
        return try XCTUnwrap(found, name)
    }

    /// Makes a file unreadable, as before first unlock, or readable again.
    func lock(_ file: URL, _ locked: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: locked ? 0o000 : 0o644], ofItemAtPath: file.path)
    }

    var messageIds: [String] { get async { await inApp.snapshot.messages.map(\.id) } }
    var cardIds: [String] { get async { await inApp.snapshot.cards.map(\.id) } }
}

/// Builds and tears down a harness per test.
@MainActor
class InAppTestCase: XCTestCase {
    func harness() -> Harness {
        let harness = Harness()
        addTeardownBlock { await harness.stop() }
        return harness
    }
}

/// An unsigned JWT that expires `expiresIn` seconds after the test clock's start.
func jwt(_ name: String, expiresIn: Double = 3600) -> String {
    let payload = "{\"sub\":\"u1\",\"exp\":\(Int(testNow.timeIntervalSince1970 + expiresIn)),\"n\":\"\(name)\"}"
    let encoded = Data(payload.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    return "h.\(encoded).s"
}

/// A provider that returns each token in turn, then repeats the last; counts its calls.
final class Provider: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String?]
    private var asked: [String] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    private var holding = false
    init(_ tokens: String?...) { self.tokens = tokens }
    var calls: [String] { lock.withLock { asked } }
    /// Calls from now on answer only after `release()`.
    func hold() { lock.withLock { holding = true } }
    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holding = false
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }
    var provide: @Sendable (String) async throws -> String? {
        { user in
            let token = self.lock.withLock { () -> String? in
                self.asked.append(user)
                return self.tokens.count > 1 ? self.tokens.removeFirst() : self.tokens.first ?? nil
            }
            await withCheckedContinuation { continuation in
                let waits = self.lock.withLock { () -> Bool in
                    if self.holding { self.held.append(continuation) }
                    return self.holding
                }
                if !waits { continuation.resume() }
            }
            return token
        }
    }
}
