import Foundation

/// Who the SDK has signed in, for the in-app module. `revision` rises with every change, so a late read is ignored.
package struct SDKIdentity: Sendable, Equatable {
    package let userId: String?
    package let anonymousId: String
    package let optedOut: Bool
    package let revision: Int
}

/// What the in-app module listens for.
package enum SDKSignal: Sendable {
    /// `identify`, `reset`, `optOut` or `optIn` ran: read `identity` again.
    case identityChanged
    /// A batch holding a track event was delivered.
    case trackDelivered
}

extension TranthorSDK {
    package var identity: SDKIdentity {
        SDKIdentity(userId: state.userId, anonymousId: state.anonymousId, optedOut: state.optedOut, revision: identityRevision)
    }
    package nonisolated var apiHost: String { configuration.host }
    package nonisolated var apiWriteKey: String { configuration.writeKey }
    /// The folder this instance stores its queue in; a companion module keeps its files below it.
    package var storageFolder: URL { store.url.deletingLastPathComponent() }
    /// Writes a file as the SDK writes its own: atomic, protected until first unlock, excluded from backup.
    package nonisolated func writeProtected(_ data: Data, to url: URL) throws { try JSONStore.write(data, to: url) }

    package func signals() -> AsyncStream<SDKSignal> {
        let id = UUID()
        return AsyncStream { continuation in
            guard !stopped else { continuation.finish(); return }
            signalListeners[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSignalListener(id) }
            }
        }
    }
    private func removeSignalListener(_ id: UUID) { signalListeners[id] = nil }
    func identityDidChange() {
        identityRevision += 1
        emit(.identityChanged)
    }
    func emit(_ signal: SDKSignal) {
        for listener in signalListeners.values { listener.yield(signal) }
    }
    func endSignals() {
        for listener in signalListeners.values { listener.finish() }
        signalListeners = [:]
    }
}
