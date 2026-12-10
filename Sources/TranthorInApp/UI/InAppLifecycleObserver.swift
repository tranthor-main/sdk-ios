#if canImport(UIKit)
import UIKit

/// Tells the client when the app comes to the front and when it leaves.
@MainActor
final class InAppLifecycleObserver {
    private var tokens: [NSObjectProtocol] = []

    var isForeground: Bool { UIApplication.shared.applicationState != .background }

    func observe(_ handler: @escaping @MainActor @Sendable (Bool) -> Void) {
        for (name, foreground) in [(UIApplication.didBecomeActiveNotification, true),
                                   (UIApplication.didEnterBackgroundNotification, false)] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(foreground) }
            })
        }
        // The app may have moved between the client starting and these observers.
        handler(isForeground)
    }

    func dispose() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }

    static func open(_ url: URL) {
        UIApplication.shared.open(url) { opened in
            if !opened { TranthorInApp.logger.warning("In-app link could not be opened.") }
        }
    }
}
#endif
