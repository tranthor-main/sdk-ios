import Foundation

/// Identity tokens (ADR-0046): a JWT the business's backend signs for one user ID. The SDK holds no secret and never
/// verifies one; it reads `exp` only to know when to ask for the next. Tokens live in memory only.
struct InAppTokens {
    /// Ask for a new token when less than this is left.
    static let renewBelow = 60.0
    /// The server accepts a token until `exp` + 120 s.
    static let usableAfterExpiry = 120.0

    private var entries: [String: (token: String, expires: Date?)] = [:]

    mutating func set(_ token: String, for userId: String) { entries[userId] = (token, Self.expiry(of: token)) }
    mutating func remove(_ userId: String) { entries[userId] = nil }
    mutating func keepOnly(_ userId: String?) { entries = entries.filter { $0.key == userId } }

    /// The user's token if it stays valid for `minimum` seconds more. One without a readable `exp` counts as valid:
    /// the server's answer decides.
    func token(for userId: String, now: Date, minimum: Double) -> String? {
        guard let entry = entries[userId] else { return nil }
        if let expires = entry.expires, expires.timeIntervalSince(now) < minimum { return nil }
        return entry.token
    }

    static func expiry(of token: String) -> Date? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }
        var payload = segments[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let exp = claims["exp"] as? Double, exp >= 0, exp < 253_402_300_799 else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
}

/// Asks the app's provider, waiting at most `timeout` seconds. Nil when it throws, answers nothing or is too slow.
func askIdentityProvider(_ provider: @escaping @Sendable (String) async throws -> String?, userId: String,
                         timeout: Double, clock: InAppClock) async -> String? {
    // Not a task group: a provider that ignores cancellation must not hold the caller past the timeout.
    let race = Race()
    return await withCheckedContinuation { continuation in
        race.start(continuation)
        race.add(Task {
            let token = (try? await provider(userId)) ?? nil
            race.finish(token.flatMap { $0.isEmpty ? nil : $0 })
        })
        race.add(Task {
            do { try await clock.sleep(timeout) } catch { return }
            race.finish(nil)
        })
    }
}

private final class Race: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?
    private var tasks: [Task<Void, Never>] = []
    private var done = false

    func start(_ continuation: CheckedContinuation<String?, Never>) { lock.withLock { self.continuation = continuation } }
    func add(_ task: Task<Void, Never>) {
        let late = lock.withLock { () -> Bool in
            if !done { tasks.append(task) }
            return done
        }
        if late { task.cancel() }
    }
    func finish(_ value: String?) {
        let (waiting, others) = lock.withLock { () -> (CheckedContinuation<String?, Never>?, [Task<Void, Never>]) in
            defer { continuation = nil; tasks = []; done = true }
            return (continuation, tasks)
        }
        others.forEach { $0.cancel() }
        waiting?.resume(returning: value)
    }
}
