import Foundation
import TranthorSDK

struct InAppRequest: Sendable {
    let url: URL
    let headers: [String: String]
    let body: Data
}

struct InAppResponse: Sendable {
    let status: Int
    /// The JSON body, when there was one.
    var body: JSONValue?
    /// The `Retry-After` header, in seconds.
    var retryAfter: Double?
    var code: String? { body?["code"]?.string }
}

/// Sends one POST. Returns for every HTTP status; throws only when no response arrived.
protocol InAppTransport: Sendable {
    func post(_ request: InAppRequest) async throws -> InAppResponse
}

/// The clock and timers, so tests drive time.
struct InAppClock: Sendable {
    let now: @Sendable () -> Date
    /// Waits for a number of seconds, a day at most; throws when cancelled.
    let sleep: @Sendable (Double) async throws -> Void

    static let live = InAppClock(now: { Date() }, sleep: { seconds in
        try await Task.sleep(nanoseconds: UInt64(max(0, min(seconds, 86_400)) * 1_000_000_000))
    })
}
