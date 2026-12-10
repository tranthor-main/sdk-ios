import Foundation

/// Who the SDK has signed in, for the in-app module. `revision` rises with every change, so a late read is ignored.
package struct SDKIdentity: Sendable, Equatable {
    package let userId: String?
    package let anonymousId: String
    package let optedOut: Bool
    package let revision: Int
    /// Rises each time `identify` is given an identity token.
    package let tokenRevision: Int
    /// Rises each time an opt-out takes effect, so an opt-out already followed by an opt-in is still seen as one.
    package let optOutCount: Int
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
        SDKIdentity(userId: state.userId, anonymousId: state.anonymousId, optedOut: state.optedOut, revision: identityRevision,
                    tokenRevision: suppliedTokenRevision, optOutCount: optOutCount)
    }
    package nonisolated var apiHost: String { configuration.host }
    package nonisolated var apiWriteKey: String { configuration.writeKey }
    package nonisolated var apiAppId: String? { configuration.appId }

    /// The signed-in user's identity token: the one delivery uses, renewed through the app's provider when it is
    /// missing or about to expire. `refused` is a token the server turned down; it is only handed back if the provider
    /// gives it again. It stays in the cache, which delivery owns and which may hold the only copy the app gave.
    package func identityToken(for userId: String, refused: String? = nil) async -> String? {
        guard !stopped, !state.optedOut, state.userId == userId else { return nil }
        if let cached = state.identityTokens.fresh(for: userId, nowMs: now(), minValidityMs: renewBelowMs), cached != refused {
            return cached
        }
        let renewed = await renew(userId)
        guard !stopped else { return nil }
        guard !state.optedOut, state.userId == userId else {
            // They opted out or signed out while the provider was answering: what it gave is not kept for them.
            if pruneTokens(keepCurrent: !state.optedOut) { persistDeliveryState() }
            return nil
        }
        let usable = state.identityTokens.fresh(for: userId, nowMs: now(), minValidityMs: -tokenGraceMs)
        return renewed || usable != refused ? usable : nil
    }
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
