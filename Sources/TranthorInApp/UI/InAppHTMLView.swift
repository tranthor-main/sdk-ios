#if canImport(UIKit)
import UIKit
import WebKit

/// An HTML message inside the safe area. The edges carry on the message's colors.
final class InAppHTMLView: UIView, UIGestureRecognizerDelegate {
    struct Actions {
        var close: @MainActor () -> Void = {}
        var tap: @MainActor (InAppMessageTap) -> Void = { _ in }
        /// Nothing of the message is left to look at.
        var gone: @MainActor () -> Void = {}
    }

    let page: InAppHTMLPage
    var webView: WKWebView { page.webView }
    /// The SDK's close button stands in until the message's own is back.
    func reload() {
        page.reload()
        arrived = true
        offerClose()
    }
    private let actions: Actions
    private let topEdge = UIView()
    private let bottomEdge = UIView()
    private(set) lazy var closeButton = makeCloseButton()
    /// A close control that is still fading in is not missing: the SDK's own appears only once the message has arrived.
    private var arrived = false
    /// A tap that did nothing: whatever the page says about its close control, the person may be looking for a way out.
    private var insists = false
    private var arrival: Task<Void, Never>?

    init(item: InAppItem, page: InAppHTMLPage, actions: Actions) {
        self.actions = actions
        self.page = page
        super.init(frame: .zero)
        page.onEvent = { [weak self] in self?.received($0) }
        page.onGone = { [weak self] in self?.actions.gone() }
        let background = InAppPalette(item.theme).background
        backgroundColor = background
        webView.isOpaque = false
        // The edges' colors are for around the web view: see-through parts of the message show its own background.
        webView.backgroundColor = background
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.accessibilityIdentifier = "tranthor.html"
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = "Message"
        for view in [topEdge, bottomEdge, webView, closeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        closeButton.isHidden = true
        let safe = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            topEdge.topAnchor.constraint(equalTo: topAnchor), topEdge.bottomAnchor.constraint(equalTo: centerYAnchor),
            topEdge.leadingAnchor.constraint(equalTo: leadingAnchor), topEdge.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomEdge.topAnchor.constraint(equalTo: centerYAnchor), bottomEdge.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomEdge.leadingAnchor.constraint(equalTo: leadingAnchor), bottomEdge.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: safe.topAnchor), webView.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: safe.leadingAnchor), webView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            closeButton.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            closeButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
        ])
        let taps = UITapGestureRecognizer(target: self, action: #selector(tapped))
        taps.cancelsTouchesInView = false
        taps.delegate = self
        addGestureRecognizer(taps)
        if let layout = page.layout { received(.layout(layout)) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, arrival == nil else { return }
        arrival = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.arrived = true
            self.offerClose()
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit { arrival?.cancel() }

    private func offerClose() {
        closeButton.isHidden = !insists && (page.layout?.hasClose == true || !arrived)
    }

    private func insist() {
        insists = true
        offerClose()
    }

    /// Seen here before the page can do anything about it. A tap that worked takes the message away first.
    @objc func tapped() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            self?.insist()
        }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    private func received(_ event: InAppHTML.Event) {
        switch event {
        case .close: actions.close()
        case .tap(let tap): actions.tap(tap)
        case .layout(let layout):
            offerClose()
            topEdge.backgroundColor = layout.top.map(UIColor.init(inApp:))
            bottomEdge.backgroundColor = layout.bottom.map(UIColor.init(inApp:))
        }
    }

    private func makeCloseButton() -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        // Readable on any message.
        configuration.baseForegroundColor = .white
        configuration.background.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        configuration.background.cornerRadius = 15
        configuration.background.backgroundInsets = NSDirectionalEdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [actions] _ in actions.close() })
        button.accessibilityLabel = "Close"
        button.accessibilityIdentifier = "tranthor.close"
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 44),
                                     button.heightAnchor.constraint(equalToConstant: 44)])
        return button
    }
}

private extension UIColor {
    convenience init(inApp color: InAppHTML.Color) {
        self.init(red: color.red, green: color.green, blue: color.blue, alpha: 1)
    }
}
#endif
