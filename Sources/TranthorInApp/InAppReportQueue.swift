import Foundation
import TranthorSDK

/// The outbox of what happened to in-app items: on disk, at most 500 reports or 7 days, sent in
/// batches of one customer. The owning actor does the sending.
struct InAppReportQueue {
    static let maximum = 500
    static let maximumAge = 7.0 * 86_400
    static let batchSize = 100

    enum Disposition: Equatable {
        /// Accepted, or refused for good: the batch is finished with.
        case remove
        /// Try again after a backoff.
        case retry
    }

    /// What becomes of a batch, by the server's status: remove it on 2xx and on any 4xx except 408, 425 and 429; retry
    /// those and 5xx. A 404 is a 4xx like the others, with `in_app_disabled` or without.
    static func disposition(status: Int) -> Disposition {
        switch status {
        case 200..<300: .remove
        case 408, 425, 429: .retry
        case 400..<500: .remove
        default: .retry
        }
    }

    private(set) var reports: [InAppReport]
    private let files: InAppFiles
    /// False until the file has been read, so a locked phone's reports are not overwritten.
    private var loaded: Bool
    /// Removals asked for while the file could not be read: they apply to what it holds once it can be.
    private var deferred: [(InAppCustomer) -> Bool] = []

    init(files: InAppFiles) {
        self.files = files
        let stored = files.loadReports()
        reports = stored ?? []
        loaded = stored != nil
    }

    var isEmpty: Bool { reports.isEmpty }

    mutating func add(_ report: InAppReport, now: Date) {
        reports.append(report)
        trim(now: now)
        save()
    }

    /// The next batch to send: the oldest reports of one customer, skipping customers in `skipping`.
    mutating func batch(now: Date, skipping: [InAppCustomer]) -> [InAppReport] {
        trim(now: now)
        guard let first = reports.first(where: { !skipping.contains($0.customer) }) else { return [] }
        return Array(reports.lazy.filter { $0.customer == first.customer }.prefix(Self.batchSize))
    }

    mutating func remove(_ batch: [InAppReport]) {
        let ids = Set(batch.map(\.eventId))
        reports.removeAll { ids.contains($0.eventId) }
        save()
    }

    mutating func removeAll(where shouldRemove: @escaping (InAppCustomer) -> Bool) {
        reload()
        let count = reports.count
        if !loaded { deferred.append(shouldRemove) }
        reports.removeAll { shouldRemove($0.customer) }
        if reports.count != count { save() }
    }

    private mutating func trim(now: Date) {
        reload()
        reports.removeAll { now.timeIntervalSince($0.at) > Self.maximumAge }
        if reports.count > Self.maximum { reports.removeFirst(reports.count - Self.maximum) }
    }

    private mutating func reload() {
        guard !loaded, let stored = files.loadReports() else { return }
        // In the order they were asked for, and only on what was stored before them.
        let kept = stored.filter { report in !deferred.contains { $0(report.customer) } }
        deferred = []
        reports = kept + reports
        loaded = true
    }

    private mutating func save() {
        reload()
        if loaded { files.save(reports) }
    }
}

extension InAppReport {
    /// The event as the events route takes it.
    var wire: JSONValue {
        var event: [String: JSONValue] = [
            "eventId": .string(eventId), "itemId": .string(itemId), "type": .string(type),
            "at": .string(at.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))]
        if let buttonId { event["buttonId"] = .string(buttonId) }
        if let reason { event["reason"] = .string(reason) }
        return .object(event)
    }
}
