import Foundation
import CryptoKit
import TranthorSDK

/// Whose feed and reports these are. A signed-in customer is their user ID; otherwise the anonymous ID.
struct InAppCustomer: Codable, Sendable, Equatable {
    var userId: String?
    var anonymousId: String?

    init(userId: String?, anonymousId: String) {
        self.userId = userId
        self.anonymousId = userId == nil ? anonymousId : nil
    }
}

/// What this device knows happened to an item, whether or not the server has heard it yet.
struct InAppMark: Codable, Sendable, Equatable {
    var types: Set<String>
    var expiresAt: Date
}

/// The last feed, kept so cards show offline, with what this device recorded about its items.
struct InAppCachedState: Codable, Sendable {
    var customer: InAppCustomer
    /// The SDK's opt-out count when this was written. A different count now means an opt-out came since, so this goes.
    /// Absent counts as none.
    var optOuts: Int?
    /// What the request asked for; an etag is only good for the same question.
    var shape: String?
    var etag: String?
    var items: [JSONValue] = []
    var marks: [String: InAppMark] = [:]
}

struct InAppReport: Codable, Sendable, Equatable {
    var customer: InAppCustomer
    var eventId: String
    var itemId: String
    var type: String
    var at: Date
    var buttonId: String?
    var reason: String?
}

/// The in-app files, beside the SDK's queue and apart from it. A write that fails leaves memory as the truth.
struct InAppFiles: Sendable {
    private let folder: URL
    private let write: @Sendable (Data, URL) throws -> Void
    private var stateURL: URL { folder.appendingPathComponent("inapp-state.json") }
    private var reportsURL: URL { folder.appendingPathComponent("inapp-reports.json") }

    /// One folder for each host and write key; the key itself is not in the name.
    init(folder: URL, host: String, writeKey: String, write: @escaping @Sendable (Data, URL) throws -> Void) {
        let digest = SHA256.hash(data: Data("\(host)|\(writeKey)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        self.folder = folder.appendingPathComponent("inapp-" + digest, isDirectory: true)
        self.write = write
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
    }

    /// Nil when the file is there but cannot be read yet (before first unlock): do not write over it. A missing or
    /// damaged file is no state.
    func loadState() -> InAppCachedState?? {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return .some(nil) }
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return .some(try? JSONDecoder().decode(InAppCachedState.self, from: data))
    }
    /// Nil when the file is there but cannot be read yet (before first unlock): do not write over it.
    func loadReports() -> [InAppReport]? {
        guard FileManager.default.fileExists(atPath: reportsURL.path) else { return [] }
        guard let data = try? Data(contentsOf: reportsURL) else { return nil }
        // Damaged content is dropped: it could never be sent.
        return (try? JSONDecoder().decode([InAppReport].self, from: data)) ?? []
    }
    func save(_ state: InAppCachedState?) { save(state, to: stateURL) }
    func save(_ reports: [InAppReport]) { save(reports.isEmpty ? nil : reports, to: reportsURL) }

    private func save<Value: Encodable>(_ value: Value?, to url: URL) {
        do {
            guard let value else {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                return
            }
            try write(JSONEncoder().encode(value), url)
        } catch {
            TranthorInApp.logger.debug("In-app state not saved: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
