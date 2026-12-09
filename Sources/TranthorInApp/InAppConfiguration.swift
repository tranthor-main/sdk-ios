import Foundation

/// Whether the app dealt with a tap itself.
public enum InAppActionResult: Sendable { case handled, notHandled }

/// Settings for ``TranthorInApp``. Every option has a default. Identity tokens and the app ID come from the SDK's own
/// `Configuration`: a signed-in customer's feed always needs a token, from `identityTokenProvider` or
/// `identify(userId:identityToken:)`.
public struct InAppConfiguration: Sendable {
    /// False fetches and shows nothing.
    public var enabled: Bool
    /// True shows messages by itself, one at a time. False is manual mode: your app draws and reports them.
    public var autoDisplay: Bool
    /// The pause after a message closes before the next one is shown. Default 30.
    public var minimumIntervalSeconds: Double
    /// How often the feed is read while the app is in the foreground. Default 60, at least 30; the server's own
    /// interval wins when it is longer.
    public var pollIntervalSeconds: Double
    /// Return false to leave a message pending; it is offered again after the next fetch.
    public var shouldShow: (@MainActor @Sendable (InAppItem) -> Bool)?
    /// Called first for every tap that goes somewhere: a button with a link, or an item with a tap link. Return
    /// `.handled` when your app did what the tap asks. A button that only closes is not passed here.
    public var onAction: (@MainActor @Sendable (InAppAction, InAppItem) -> InAppActionResult)?
    /// Links the SDK may open itself when `onAction` is nil or answers `.notHandled`, such as `shop://` or
    /// `https://shop.example.com/`. Empty by default, so nothing opens until you list it.
    public var allowedLinkPrefixes: [String]
    /// Hosts images may be loaded from; nil allows any `https` host.
    public var allowedImageHosts: [String]?

    /// Creates a configuration.
    public init(enabled: Bool = true, autoDisplay: Bool = true, minimumIntervalSeconds: Double = 30, pollIntervalSeconds: Double = 60,
                shouldShow: (@MainActor @Sendable (InAppItem) -> Bool)? = nil,
                onAction: (@MainActor @Sendable (InAppAction, InAppItem) -> InAppActionResult)? = nil,
                allowedLinkPrefixes: [String] = [], allowedImageHosts: [String]? = nil) {
        self.enabled = enabled
        self.autoDisplay = autoDisplay
        self.minimumIntervalSeconds = minimumIntervalSeconds
        self.pollIntervalSeconds = pollIntervalSeconds
        self.shouldShow = shouldShow
        self.onAction = onAction
        self.allowedLinkPrefixes = allowedLinkPrefixes
        self.allowedImageHosts = allowedImageHosts
    }
}

/// What happened to an item.
public enum InAppReportType: String, Sendable { case shown, clicked, dismissed, read }

/// How an item was closed without a click.
public enum InAppDismissReason: String, Sendable {
    case closeButton = "close_button"
    case swipe, back, scrim, auto, app
}

/// What is waiting for the current customer.
public struct InAppSnapshot: Sendable, Equatable {
    /// Messages not yet shown, in the order the server wants them.
    public let messages: [InAppItem]
    /// Open cards: pinned first, then newest.
    public let cards: [InAppItem]
    /// Cards not marked read, for a badge.
    public var unreadCount: Int { cards.filter { !$0.read }.count }
}

/// How a request for the feed went.
public enum InAppRefreshResult: Sendable, Equatable {
    /// Why nothing was requested, or why the answer was thrown away.
    public enum SkipReason: Sendable, Equatable { case disabled, optedOut, identityTokenMissing, backingOff, customerChanged }
    /// New items arrived.
    case updated
    /// The server said nothing changed.
    case unchanged
    /// Nothing was requested.
    case skipped(SkipReason)
    /// The request failed. `status` is nil when there was no response; `code` is the server's error code.
    case failed(status: Int?, code: String?)
}
