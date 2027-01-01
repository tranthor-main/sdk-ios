import Foundation
import os
import TranthorSDK

/// In-app messages and content cards for an app that already uses ``TranthorSDK``. It reads the feed of whoever the
/// SDK has signed in, keeps it on disk, shows messages one at a time and records what happened to each item.
///
/// It fetches after `identify` and `reset`, when the app comes to the foreground, every minute while it stays there,
/// a few seconds after a track event is sent, and when you call ``refresh()``. Never in the background. While the SDK
/// is opted out it requests and keeps nothing. Retain the instance.
public actor TranthorInApp {
    private let configuration: InAppConfiguration
    private let sdk: TranthorSDK
    private let transport: any InAppTransport
    private let clock: InAppClock
    private let presenter: (any InAppPresenting)?
    private let uuid: @Sendable () -> String
    private let opener: @MainActor @Sendable (URL) -> Void
    private let files: InAppFiles
    private let base: String
    static let logger = Logger(subsystem: "com.tranthor.sdk", category: "in-app")

    private var stopped = false
    private var foreground: Bool
    private var optedOut = false
    private var identityRevision = -1
    /// The SDK's opt-out count when identity was last read, or when the stored files were written. A different count
    /// means an opt-out happened since, even if an opt-in followed. A count that went down (its file was lost) is
    /// treated the same: wiping is the safe way to be wrong.
    private var optOutCount: Int?
    private var customer: InAppCustomer?
    /// Rises whenever the customer changes, so a late answer for the previous one is thrown away.
    private var generation = 0
    private var cache: InAppCachedState?
    /// True while the state file is there but cannot be read (before first unlock): it is not written over.
    private var stateUnread = false
    private var items: [InAppItem] = []
    private var observers: [UUID: AsyncStream<InAppSnapshot>.Continuation] = [:]
    private var signalTask: Task<Void, Never>?
    #if canImport(UIKit)
    private var lifecycle: InAppLifecycleObserver?
    #endif

    // Fetching.
    private var fetching: (generation: Int, task: Task<InAppRefreshResult, Never>)?
    private var pollTask: Task<Void, Never>?
    private var trackTask: Task<Void, Never>?
    private var lastFetch: Date?
    private var lastTrackFetch: Date?
    private var serverPollSeconds = 0.0
    private var failures = 0
    // Two clocks: the server asking us to wait holds for any customer, a refusal only for the one refused.
    private var serverWait = Date.distantPast
    private var refusedWait = Date.distantPast

    // Identity.
    /// The token the last refused feed request carried, so the next one asks for another.
    private var refusedToken: String?
    private var tokenRevision = 0

    // Reports.
    private var queue: InAppReportQueue
    private var flushTask: Task<Void, Never>?
    private var flushTimer: Task<Void, Never>?
    private var flushTimerDue = Date.distantFuture
    private var reportWait = Date.distantPast
    private var reportFailures = 0

    // Showing.
    private var presenting = false
    private var showSession = 0
    private var nextShow = Date.distantPast
    private var showTimer: Task<Void, Never>?
    /// Closed or impossible to draw: not offered again while the app runs.
    private var finished: Set<String> = []
    /// Refused by `shouldShow`: offered again after the next fetch.
    private var declined: Set<String> = []
    private var warnedLinks: Set<String> = []

    /// HTML only when the SDK itself will draw it.
    private let formats: [String]
    private static let actions = ["url", "dismiss"]
    private static let platform = "ios"
    private var shape: String { (formats + Self.actions + [Self.platform]).joined(separator: ",") }
    private static let reportDelay = 1.0
    private static let heldReportRetry = 60.0
    /// The longest a message lives; the mark of an item the cache does not hold lasts this long.
    private static let unknownItemLife = 90.0 * 86_400

    /// Reads and shows in-app items for whoever `sdk` has signed in, using the SDK's host and write key.
    public init(configuration: InAppConfiguration = InAppConfiguration(), sdk: TranthorSDK) async {
        #if canImport(UIKit)
        let presenter: (any InAppPresenting)? = await InAppWindowPresenter(allowedImageHosts: configuration.allowedImageHosts)
        let observer = await InAppLifecycleObserver()
        let foreground = await observer.isForeground
        await self.init(configuration: configuration, sdk: sdk, transport: InAppURLSessionTransport(), clock: .live,
                        presenter: presenter, foreground: foreground,
                        opener: { url in InAppLifecycleObserver.open(url) })
        lifecycle = observer
        await observer.observe { [weak self] isForeground in
            Task {
                if isForeground { await self?.enterForeground() } else { await self?.enterBackground() }
            }
        }
        #else
        await self.init(configuration: configuration, sdk: sdk, transport: InAppURLSessionTransport(), clock: .live)
        #endif
    }

    init(configuration: InAppConfiguration, sdk: TranthorSDK, transport: any InAppTransport, clock: InAppClock,
         presenter: (any InAppPresenting)? = nil, foreground: Bool = true,
         uuid: @escaping @Sendable () -> String = { UUID().uuidString },
         opener: @escaping @MainActor @Sendable (URL) -> Void = { _ in }) async {
        self.configuration = configuration
        self.sdk = sdk
        self.transport = transport
        self.clock = clock
        self.presenter = presenter
        let drawsHTML = configuration.autoDisplay && presenter?.drawsHTML == true
        formats = InAppItem.Format.allCases.filter { $0 != .html || drawsHTML }.map(\.rawValue)
        self.foreground = foreground
        self.uuid = uuid
        self.opener = opener
        var host = sdk.apiHost
        while host.hasSuffix("/") { host.removeLast() }
        base = host + "/api/public/apps/in-app/"
        files = InAppFiles(folder: await sdk.storageFolder, host: host, writeKey: sdk.apiWriteKey,
                           write: { data, url in try sdk.writeProtected(data, to: url) })
        queue = InAppReportQueue(files: files)
        if let stored = files.loadState() { cache = stored } else { stateUnread = true }
        // What the files on disk were written under. Unknown while the state file cannot be read: nothing can be
        // compared, and nothing from it is shown.
        optOutCount = stateUnread ? nil : (cache?.optOuts ?? 0)
        guard configuration.enabled else { return }
        let signals = await sdk.signals()
        signalTask = Task { [weak self] in
            for await signal in signals {
                guard let self else { return }
                await self.handle(signal)
            }
        }
        apply(await sdk.identity)
        if foreground {
            startFetch()
            scheduleFlush(after: Self.reportDelay)
        }
    }

    deinit {
        signalTask?.cancel()
        pollTask?.cancel()
        trackTask?.cancel()
        flushTimer?.cancel()
        showTimer?.cancel()
        for observer in observers.values { observer.finish() }
        #if canImport(UIKit)
        let lifecycle = lifecycle
        Task { @MainActor in lifecycle?.dispose() }
        #endif
    }

    // MARK: - Reading

    /// Reads the feed from the server now. Calls made while one is running share its answer. A wait the server asked
    /// for still holds.
    @discardableResult
    public func refresh() async -> InAppRefreshResult {
        await syncIdentity()
        return await fetch()
    }

    /// The messages not yet shown, after reading the feed if it has not been read in the last five seconds. In manual
    /// mode, draw these and call ``reportShown(_:)``, ``tap(_:button:)`` and ``dismiss(_:reason:)``.
    public func fetchMessages() async -> [InAppItem] {
        await refreshIfStale()
        return live(.message)
    }

    /// The open cards, pinned first then newest, after reading the feed likewise.
    public func fetchCards() async -> [InAppItem] {
        await refreshIfStale()
        return live(.card)
    }

    /// What is waiting now, from memory: nothing is requested.
    public var snapshot: InAppSnapshot { InAppSnapshot(messages: live(.message), cards: live(.card)) }

    /// The current snapshot, then one after every change. Use it for a badge.
    public func updates() -> AsyncStream<InAppSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard !stopped else { continuation.finish(); return }
            observers[id] = continuation
            continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
            continuation.yield(snapshot)
        }
    }

    // MARK: - Reporting

    /// Records what happened to an item. It takes effect on ``snapshot`` at once and is queued on disk until the
    /// server has it. Each type counts once per item.
    func report(_ itemId: String, _ type: InAppReportType, buttonId: String? = nil,
                       reason: InAppDismissReason? = nil) async {
        await syncIdentity()
        record(itemId, type, buttonId: buttonId, reason: reason)
    }

    /// A card was at least half visible for a second, or a message was fully on screen.
    public func reportShown(_ itemId: String) async { await report(itemId, .shown) }
    /// Marks a card read.
    public func markRead(_ itemId: String) async { await report(itemId, .read) }
    /// Removes an item for this customer.
    public func dismiss(_ itemId: String, reason: InAppDismissReason = .app) async {
        await report(itemId, .dismissed, reason: reason)
    }

    /// A tap on an item, or on one of its buttons: reports it, then asks `onAction`, then opens the link if it is
    /// under an allowed prefix. A button that only closes is reported dismissed, and `onAction` is not asked. The
    /// ready-made views call this.
    public func tap(_ item: InAppItem, button: InAppButton? = nil) async {
        await syncIdentity()
        await performTap(item, button: button)
    }

    /// Stops fetching and showing. Queued reports stay on disk.
    public func shutdown() async {
        guard !stopped else { return }
        stopped = true
        signalTask?.cancel(); signalTask = nil
        cancelFetchTimers()
        flushTimer?.cancel(); flushTimer = nil
        showTimer?.cancel(); showTimer = nil
        showSession += 1
        for observer in observers.values { observer.finish() }
        observers = [:]
        #if canImport(UIKit)
        await lifecycle?.dispose()
        lifecycle = nil
        #endif
        await presenter?.dismiss()
    }

    // MARK: - Lifecycle and identity

    func enterForeground() {
        guard !stopped, configuration.enabled, !foreground else { return }
        foreground = true
        let since = lastFetch.map { clock.now().timeIntervalSince($0) }
        if let since, since < 5 {
            schedulePoll(after: pollSeconds - since)
            pump()
        } else {
            startFetch()
        }
        scheduleFlush(after: Self.reportDelay)
    }

    func enterBackground() {
        foreground = false
        cancelFetchTimers()
        flushTimer?.cancel(); flushTimer = nil
        showTimer?.cancel(); showTimer = nil
    }

    private func cancelFetchTimers() {
        pollTask?.cancel(); pollTask = nil
        trackTask?.cancel(); trackTask = nil
    }

    private func handle(_ signal: SDKSignal) async {
        guard !stopped else { return }
        switch signal {
        case .identityChanged:
            let before = generation
            await syncIdentity()
            guard foreground, !optedOut else { return }
            // A new customer at once; the same one identified again only if the feed is not fresh.
            if generation != before || lastFetch.map({ clock.now().timeIntervalSince($0) >= 5 }) ?? true { startFetch() }
        case .trackDelivered:
            scheduleTrackFetch()
        }
    }

    private func syncIdentity() async {
        guard configuration.enabled, !stopped else { return }
        apply(await sdk.identity)
    }

    private func apply(_ identity: SDKIdentity) {
        guard identity.revision >= identityRevision else { return }
        identityRevision = identity.revision
        // An opt-out always wipes this customer's data, even when an opt-in came before this read saw it.
        let optedOutSince = optOutCount.map { identity.optOutCount != $0 } ?? false
        optOutCount = identity.optOutCount
        if identity.optedOut || optedOutSince {
            if !optedOut || optedOutSince { wipeForOptOut() }
            optedOut = identity.optedOut
            if identity.optedOut { return }
        }
        optedOut = false
        let next = InAppCustomer(userId: identity.userId, anonymousId: identity.anonymousId)
        if identity.tokenRevision != tokenRevision {
            // A new token is something new to try: no waiting out the last refusal, and held reports can go.
            tokenRevision = identity.tokenRevision
            refusedToken = nil
            refusedWait = .distantPast
            lastFetch = nil
            scheduleFlush(after: Self.reportDelay)
        }
        guard next != customer else { return }
        let previous = customer ?? cache?.customer
        customer = next
        changeCustomer()
        // A logged-out customer's reports go with their feed. A visitor who signs in keeps theirs.
        if let previous, previous != next, previous.userId != nil || next.userId == nil {
            queue.removeAll { $0 == previous }
        }
        if let userId = next.userId { queue.removeAll { $0.userId != nil && $0.userId != userId } }
        if cache?.customer != next {
            cache = InAppCachedState(customer: next, optOuts: optOutCount)
            saveState()
        }
        items = parse(cache?.items ?? [])
        changed()
    }

    /// Opt-out: nothing is kept for the customer, in memory or on disk.
    private func wipeForOptOut() {
        customer = nil
        changeCustomer()
        cache = nil
        items = []
        stateUnread = false
        files.save(nil as InAppCachedState?)
        queue.removeAll { _ in true }
        cancelFetchTimers()
        changed()
    }

    /// Forgets everything held for the previous customer in memory, and takes their message off the screen.
    private func changeCustomer() {
        generation += 1
        refusedToken = nil
        refusedWait = .distantPast
        lastFetch = nil
        finished = []
        declined = []
        nextShow = .distantPast
        showTimer?.cancel(); showTimer = nil
        if presenting {
            showSession += 1
            presenting = false
            let presenter = presenter
            Task { await presenter?.dismiss() }
        }
    }

    // MARK: - Fetching

    private var pollSeconds: Double {
        let configured = configuration.pollIntervalSeconds
        return max(30, configured.isFinite && configured > 0 ? configured : 60, serverPollSeconds)
    }

    private func startFetch() {
        Task { await fetch() }
    }

    private func refreshIfStale() async {
        await syncIdentity()
        if let running = fetching, running.generation == generation { _ = await running.task.value; return }
        if let lastFetch, clock.now().timeIntervalSince(lastFetch) < 5 { return }
        await fetch()
    }

    @discardableResult
    private func fetch() async -> InAppRefreshResult {
        guard configuration.enabled, !stopped else { return .skipped(.disabled) }
        if let running = fetching, running.generation == generation { return await running.task.value }
        let task = Task { await readFeed() }
        fetching = (generation, task)
        let current = generation
        let result = await task.value
        if fetching?.generation == current { fetching = nil }
        return result
    }

    private func readFeed() async -> InAppRefreshResult {
        let result = await requestFeed()
        afterFetch(result)
        return result
    }

    private func requestFeed() async -> InAppRefreshResult {
        guard !optedOut, let customer else { return .skipped(.optedOut) }
        guard clock.now() >= max(serverWait, refusedWait) else { return .skipped(.backingOff) }
        let generation = generation
        var body: [String: JSONValue] = [
            "limit": 50, "formats": .array(formats.map(JSONValue.string)),
            "actions": .array(Self.actions.map(JSONValue.string)),
            "sdk": ["name": "ios", "version": .string(TranthorSDKVersion.current)], "platform": .string(Self.platform)]
        if cache?.shape == shape, let etag = cache?.etag { body["etag"] = .string(etag) }
        lastFetch = clock.now()
        let sent: Sent
        do { sent = try await send("feed", customer, body) }
        catch {
            guard generation == self.generation else { return .skipped(.customerChanged) }
            backOff(retryAfter: nil)
            return .failed(status: nil, code: nil)
        }
        guard generation == self.generation, !stopped else { return .skipped(.customerChanged) }
        guard let response = sent.response else { return .skipped(.identityTokenMissing) }
        guard response.status == 200, let served = response.body?["items"]?.array else { return refused(response, token: sent.token) }
        failures = 0
        serverWait = .distantPast
        refusedWait = .distantPast
        if let seconds = response.body?["pollAfterSeconds"]?.number, seconds > 0, seconds.isFinite {
            serverPollSeconds = min(seconds, 86_400)
        }
        if response.body?["unchanged"]?.bool == true { return .unchanged }
        var next = cache ?? InAppCachedState(customer: customer, optOuts: optOutCount)
        next.shape = shape
        next.etag = response.body?["etag"]?.string
        next.items = served
        cache = next
        items = parse(served)
        saveState()
        changed()
        return .updated
    }

    private func refused(_ response: InAppResponse, token: String?) -> InAppRefreshResult {
        let status = response.status
        if status == 404, response.code == "in_app_disabled" {
            // The workspace switched in-app off: nothing cached should be shown either.
            serverWait = clock.now().addingTimeInterval(3600)
            cache?.items = []
            cache?.etag = nil
            items = []
            saveState()
            changed()
        } else if status == 429 {
            serverWait = clock.now().addingTimeInterval(response.retryAfter ?? 60)
        } else if status == 408 || status == 425 || status >= 500 || status < 400 {
            backOff(retryAfter: response.retryAfter)
        } else {
            // A refusal the SDK cannot fix: wait for the app to sort out its key or its token signing.
            refusedWait = clock.now().addingTimeInterval(300)
            // Only a refusal of the token itself: a bad write key says nothing about it.
            if status == 401 || status == 403, response.code?.hasPrefix("identity_") == true { refusedToken = token }
        }
        return .failed(status: status, code: response.code)
    }

    private func backOff(retryAfter: Double?) {
        failures = min(failures + 1, 16)
        // Doubles the minute between polls, so the first wait is two.
        serverWait = clock.now().addingTimeInterval(retryAfter ?? min(600, 60 * pow(2, Double(failures))))
    }

    private func afterFetch(_ result: InAppRefreshResult) {
        guard !stopped, result != .skipped(.customerChanged) else { return }
        // The network is there, so anything still waiting can go.
        if result == .updated || result == .unchanged { scheduleFlush(after: 0) }
        declined = []
        pump()
        let wait = max(serverWait, refusedWait).timeIntervalSince(clock.now())
        schedulePoll(after: wait > 0 ? wait : pollSeconds)
    }

    private func schedulePoll(after seconds: Double) {
        pollTask?.cancel(); pollTask = nil
        guard foreground, !stopped, !optedOut else { return }
        let sleep = clock.sleep
        pollTask = Task { [weak self] in
            do { try await sleep(max(0, seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.startFetch()
        }
    }

    /// A track event may have started a journey: fetch 3 seconds after it was sent, at most once every 15 seconds.
    private func scheduleTrackFetch() {
        guard foreground, !stopped, !optedOut, trackTask == nil else { return }
        let now = clock.now()
        let due = max(now.addingTimeInterval(3), lastTrackFetch?.addingTimeInterval(15) ?? now)
        let sleep = clock.sleep
        trackTask = Task { [weak self] in
            do { try await sleep(due.timeIntervalSince(now)) } catch { return }
            await self?.trackFetchDue()
        }
    }

    private func trackFetchDue() {
        trackTask = nil
        lastTrackFetch = clock.now()
        startFetch()
    }

    // MARK: - Requests

    private struct Sent {
        /// Nil when a signed-in customer has no token: nothing was sent.
        var response: InAppResponse?
        /// The token had expired and no new one could be had.
        var tokenUnavailable = false
        /// The identity token that went with the answer.
        var token: String?
    }

    /// One request for one customer, with their token. An expired token is renewed and the request sent once more.
    /// Throws only when no response arrived.
    private func send(_ route: String, _ customer: InAppCustomer, _ fields: [String: JSONValue]) async throws -> Sent {
        guard let url = URL(string: base + route) else { throw URLError(.badURL) }
        var body = fields
        var headers = ["Authorization": sdk.apiWriteKey, "Content-Type": "application/json"]
        if let appId = sdk.apiAppId { headers["x-tranthor-app-id"] = appId }
        guard let userId = customer.userId else {
            body["anonymousId"] = .string(customer.anonymousId ?? "")
            return Sent(response: try await post(url, headers, body))
        }
        body["userId"] = .string(userId)
        guard let token = await sdk.identityToken(for: userId, refused: refusedToken) else { return Sent() }
        headers["x-tranthor-identity-token"] = token
        let response = try await post(url, headers, body)
        guard response.status == 401, response.code == "identity_token_expired" else {
            return Sent(response: response, token: token)
        }
        guard let renewed = await sdk.identityToken(for: userId, refused: token) else {
            return Sent(response: response, tokenUnavailable: true, token: token)
        }
        headers["x-tranthor-identity-token"] = renewed
        let again = try await post(url, headers, body)
        // An app that keeps handing back an expired token says nothing about what was being sent: hold it.
        let stillExpired = again.status == 401 && again.code == "identity_token_expired"
        return Sent(response: again, tokenUnavailable: stillExpired, token: renewed)
    }

    private func post(_ url: URL, _ headers: [String: String], _ body: [String: JSONValue]) async throws -> InAppResponse {
        try await transport.post(InAppRequest(url: url, headers: headers, body: JSONEncoder().encode(JSONValue.object(body))))
    }

    // MARK: - Reports

    var pendingReportCount: Int { queue.reports.count }

    private func record(_ itemId: String, _ type: InAppReportType, buttonId: String? = nil, reason: InAppDismissReason? = nil) {
        guard configuration.enabled, !stopped, !optedOut, !itemId.isEmpty, let customer else { return }
        var state = cache ?? InAppCachedState(customer: customer, optOuts: optOutCount)
        var mark = state.marks[itemId] ?? InAppMark(types: [], expiresAt: items.first { $0.id == itemId }?.expiresAt
            ?? clock.now().addingTimeInterval(Self.unknownItemLife))
        guard mark.types.insert(type.rawValue).inserted else { return }
        state.marks[itemId] = mark
        let now = clock.now()
        state.marks = state.marks.filter { $0.value.expiresAt > now || $0.key == itemId }
        while state.marks.count > InAppReportQueue.maximum,
              let oldest = state.marks.filter({ $0.key != itemId }).min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
            state.marks[oldest] = nil
        }
        cache = state
        // Queued before the item is marked done: a process killed between the two repeats a report, never loses one.
        queue.add(InAppReport(customer: customer, eventId: uuid(), itemId: itemId, type: type.rawValue, at: now,
                              buttonId: buttonId, reason: reason?.rawValue), now: now)
        saveState()
        changed()
        // A tap may open a link that leaves the app, so a click does not wait to be batched.
        scheduleFlush(after: type == .clicked ? 0 : Self.reportDelay)
    }

    private func scheduleFlush(after seconds: Double) {
        guard !stopped, foreground, !queue.isEmpty else { return }
        let due = max(clock.now().addingTimeInterval(seconds), reportWait)
        if flushTimer != nil, flushTimerDue <= due { return }
        flushTimer?.cancel()
        flushTimerDue = due
        let sleep = clock.sleep
        let delay = due.timeIntervalSince(clock.now())
        flushTimer = Task { [weak self] in
            do { try await sleep(max(0, delay)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.flushTimerFired()
        }
    }

    private func flushTimerFired() async {
        flushTimer = nil
        await flushReports()
    }

    /// Sends the queued reports now, unless the server asked to wait.
    func flushReports() async {
        // A flush asked for while one runs starts after it, so it covers reports added in the meantime.
        let previous = flushTask
        let task = Task {
            await previous?.value
            await drain()
        }
        flushTask = task
        await task.value
    }

    private func drain() async {
        var held: [InAppCustomer] = []
        while !stopped, !optedOut, clock.now() >= reportWait {
            let batch = queue.batch(now: clock.now(), skipping: held)
            guard let customer = batch.first?.customer else { break }
            let sent: Sent
            do { sent = try await send("events", customer, ["events": .array(batch.map(\.wire)), "platform": .string(Self.platform)]) }
            catch { reportBackOff(retryAfter: nil); break }
            // Once shut down, a newer client may own the file: leave it alone. The server ignores a repeat.
            guard !stopped else { return }
            guard let response = sent.response, !sent.tokenUnavailable else { held.append(customer); continue }
            switch InAppReportQueue.disposition(status: response.status) {
            case .remove:
                reportFailures = 0
                queue.remove(batch)
                continue
            case .retry:
                reportBackOff(retryAfter: response.retryAfter)
            }
            break
        }
        if !queue.isEmpty {
            let wait = reportWait.timeIntervalSince(clock.now())
            scheduleFlush(after: wait > 0 ? wait : Self.heldReportRetry)
        }
    }

    private func reportBackOff(retryAfter: Double?) {
        reportFailures = min(reportFailures + 1, 16)
        reportWait = clock.now().addingTimeInterval(retryAfter ?? min(600, 60 * pow(2, Double(reportFailures - 1))))
    }

    // MARK: - Showing

    private func pump() {
        guard configuration.autoDisplay, presenter != nil, foreground, !stopped, !optedOut, !presenting else { return }
        let wait = nextShow.timeIntervalSince(clock.now())
        if wait > 0 { schedulePump(after: wait); return }
        let candidates = live(.message).filter { $0.format != nil && !finished.contains($0.id) && !declined.contains($0.id) }
        guard !candidates.isEmpty else { return }
        presenting = true
        showSession += 1
        let session = showSession
        Task { await show(candidates, session: session) }
    }

    private func schedulePump(after seconds: Double) {
        guard showTimer == nil, foreground, !stopped else { return }
        let sleep = clock.sleep
        showTimer = Task { [weak self] in
            do { try await sleep(seconds) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.pumpTimerFired()
        }
    }

    private func pumpTimerFired() {
        showTimer = nil
        pump()
    }

    private func show(_ candidates: [InAppItem], session: Int) async {
        var next: InAppItem?
        for item in candidates {
            if let shouldShow = configuration.shouldShow, !(await shouldShow(item)) {
                guard session == showSession else { return }
                declined.insert(item.id)
                continue
            }
            next = item
            break
        }
        guard session == showSession else { return }
        // It may have expired or been dealt with while the app was deciding.
        if let item = next, !live(.message).contains(where: { $0.id == item.id }) {
            presenting = false
            pump()
            return
        }
        guard let item = next, let presenter, foreground else { presenting = false; return }
        let result = await presenter.present(item, events: events(for: item, generation: generation))
        guard session == showSession else { return }
        presenting = false
        switch result {
        case .closed:
            finished.insert(item.id)
            let seconds = configuration.minimumIntervalSeconds
            nextShow = clock.now().addingTimeInterval(seconds.isFinite && seconds >= 0 ? seconds : 30)
        case .skipped:
            finished.insert(item.id)
        case .notReady:
            nextShow = clock.now().addingTimeInterval(1)
        }
        pump()
    }

    /// What the presenter calls. Nothing is recorded once the customer has changed.
    private func events(for item: InAppItem, generation: Int) -> InAppPresentationEvents {
        InAppPresentationEvents(
            shown: { [weak self] in await self?.presented(item, generation: generation, .shown) },
            tapped: { [weak self] tap in await self?.presentedTap(item, tap, generation: generation) },
            dismissed: { [weak self] reason in await self?.presented(item, generation: generation, .dismissed, reason: reason) })
    }

    private func presented(_ item: InAppItem, generation: Int, _ type: InAppReportType, reason: InAppDismissReason? = nil) async {
        await syncIdentity()
        guard generation == self.generation else { return }
        record(item.id, type, reason: reason)
    }

    private func presentedTap(_ item: InAppItem, _ tap: InAppMessageTap, generation: Int) async {
        await syncIdentity()
        guard generation == self.generation else { return }
        await performTap(item, button: tap.button, link: tap.link)
    }

    private func performTap(_ item: InAppItem, button: InAppButton?, link: String? = nil) async {
        guard !stopped else { return }
        for report in InAppTapRule.reports(for: item, button: button, link: link) {
            record(item.id, report.type, buttonId: report.buttonId, reason: report.reason)
        }
        let action = link.map(InAppAction.url) ?? button?.action ?? item.content.tapAction.map(InAppAction.url)
        // A button that only closes has been reported dismissed: there is nothing for the app to do.
        guard let action, case .url(let link) = action else { return }
        if let onAction = configuration.onAction, await onAction(action, item) == .handled { return }
        if InAppLinks.canOpen(link, allowedPrefixes: configuration.allowedLinkPrefixes), let url = URL(string: link) {
            await opener(url)
        } else if warnedLinks.insert(item.id).inserted {
            Self.logger.warning("In-app item \(item.id, privacy: .public): link not opened. Handle it in onAction or add its prefix to allowedLinkPrefixes.")
        }
    }

    // MARK: - What is live

    private func parse(_ served: [JSONValue]) -> [InAppItem] {
        // What was stored may have been asked for when the SDK could draw HTML, and now it does not.
        served.compactMap { InAppItem.parse($0, imageHosts: configuration.allowedImageHosts) }
            .filter { $0.format.map { formats.contains($0.rawValue) } ?? true }
    }

    private func live(_ kind: InAppItem.Kind) -> [InAppItem] {
        let now = clock.now()
        let marks = cache?.marks ?? [:]
        let found = items.compactMap { item -> InAppItem? in
            guard item.kind == kind, item.expiresAt > now else { return nil }
            let done = marks[item.id]?.types ?? []
            // A dismissed item is gone, and a message is consumed once shown.
            if done.contains(InAppReportType.dismissed.rawValue) { return nil }
            if kind == .message, done.contains(InAppReportType.shown.rawValue) || done.contains(InAppReportType.clicked.rawValue) { return nil }
            var item = item
            if done.contains(InAppReportType.read.rawValue) { item.read = true }
            return item
        }
        guard kind == .card else { return found }
        return found.sorted { ($0.pinned ? 1 : 0, $0.createdAt) > ($1.pinned ? 1 : 0, $1.createdAt) }
    }

    private func changed() {
        let snapshot = snapshot
        for observer in observers.values { observer.yield(snapshot) }
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    /// Writes the state, unless the stored one cannot be read yet. Once it can, the same customer's stored marks are
    /// kept with the ones made meanwhile, so nothing already reported is reported again.
    private func saveState() {
        if stateUnread {
            guard let stored = files.loadState() else { return }
            stateUnread = false
            if let stored, stored.customer == cache?.customer, (stored.optOuts ?? 0) == (cache?.optOuts ?? 0) {
                cache?.marks.merge(stored.marks) { current, old in
                    InAppMark(types: current.types.union(old.types), expiresAt: max(current.expiresAt, old.expiresAt))
                }
            }
        }
        files.save(cache)
    }
}
