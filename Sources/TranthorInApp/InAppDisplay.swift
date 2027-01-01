import Foundation

/// How showing a message ended.
enum InAppPresentation: Sendable, Equatable {
    /// It was on screen and has closed.
    case closed
    /// It cannot be drawn; not offered again while the app runs.
    case skipped
    /// Something else is in the way (system UI, no screen yet); try again shortly.
    case notReady
}

/// A tap on a message: on a button, on a link inside its HTML, or on the message itself when both are nil.
struct InAppMessageTap: Sendable, Equatable {
    var button: InAppButton?
    /// Goes before what the button does.
    var link: String?
}

/// What the presenter tells the SDK about the message it draws.
struct InAppPresentationEvents: Sendable {
    let shown: @Sendable () async -> Void
    let tapped: @Sendable (InAppMessageTap) async -> Void
    let dismissed: @Sendable (InAppDismissReason) async -> Void
}

/// Draws one message at a time.
@MainActor
protocol InAppPresenting: AnyObject, Sendable {
    /// Whether it can draw an `html` message; the server is asked for them only then.
    nonisolated var drawsHTML: Bool { get }
    func present(_ item: InAppItem, events: InAppPresentationEvents) async -> InAppPresentation
    /// Takes down what is on screen without reporting: the customer changed.
    func dismiss()
}

extension InAppPresenting {
    nonisolated var drawsHTML: Bool { false }
}

/// What a tap means for the reports: the one place that decides it. A button that only closes, such as "Not now", is
/// a dismissal that keeps its button id; a tap that goes somewhere is a click, and a tap on something with no action is
/// not. A card tapped for anything but closing is also read.
enum InAppTapRule {
    static func reports(for item: InAppItem, button: InAppButton?, link: String? = nil) -> [(type: InAppReportType, buttonId: String?, reason: InAppDismissReason?)] {
        if link == nil, let button, button.action == .dismiss { return [(.dismissed, button.id, .closeButton)] }
        var reports: [(type: InAppReportType, buttonId: String?, reason: InAppDismissReason?)] = []
        if button != nil || link != nil || item.content.tapAction != nil { reports.append((.clicked, button?.id, nil)) }
        if item.kind == .card { reports.append((.read, nil, nil)) }
        return reports
    }
}
