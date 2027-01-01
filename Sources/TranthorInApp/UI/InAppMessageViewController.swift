#if canImport(UIKit)
import UIKit

/// How the person closed a message.
enum InAppClosing {
    case dismissed(InAppDismissReason)
    case tapped(InAppMessageTap)
}

/// Puts a message view where its format belongs: in a sheet, a centred dialog, the whole screen or at an edge.
final class InAppMessageViewController: UIViewController {
    enum Style { case sheet, formSheet, dialog, fullscreen, banner(bottom: Bool) }

    let style: Style
    private(set) var messageView: InAppMessageView!
    /// Instead of `messageView`, for an HTML message.
    private(set) var htmlView: InAppHTMLView?
    private let background: UIColor
    private let cornerRadius: CGFloat
    private let onClose: @MainActor (InAppClosing) -> Void

    init(item: InAppItem, style: Style, image: UIImage?, textScale: CGFloat, page: InAppHTMLPage? = nil,
         onGone: @escaping @MainActor () -> Void = {}, onClose: @escaping @MainActor (InAppClosing) -> Void) {
        self.style = style
        self.onClose = onClose
        let palette = InAppPalette(item.theme)
        background = palette.background
        cornerRadius = palette.cornerRadius
        super.init(nibName: nil, bundle: nil)
        if let page {
            let html = InAppHTMLView(item: item, page: page, actions: InAppHTMLView.Actions(
                close: { onClose(.dismissed(.closeButton)) }, tap: { onClose(.tapped($0)) }, gone: onGone))
            html.translatesAutoresizingMaskIntoConstraints = false
            htmlView = html
            return
        }
        let layout: InAppMessageView.Layout
        switch style {
        case .sheet: layout = .sheet
        case .formSheet: layout = .sheet
        case .dialog: layout = .dialog
        case .fullscreen: layout = .fullscreen
        case .banner: layout = .banner
        }
        messageView = InAppMessageView(item: item, layout: layout, image: image, textScale: textScale,
                                       actions: InAppMessageView.Actions(
                                        close: { onClose(.dismissed(.closeButton)) },
                                        button: { onClose(.tapped(InAppMessageTap(button: $0))) },
                                        tap: { onClose(.tapped(InAppMessageTap())) }))
        messageView.translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        // A banner's view lets touches around the banner reach the app.
        if case .banner = style { view = InAppPassthroughView() } else { view = UIView() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        switch style {
        case .sheet, .formSheet, .fullscreen:
            view.backgroundColor = background
            let content: UIView = htmlView ?? messageView
            view.addSubview(content)
            pin(content, to: view)
            view.accessibilityViewIsModal = true
        case .dialog:
            view.accessibilityViewIsModal = true
            addDialog()
        case .banner(let bottom):
            addBanner(bottom: bottom)
        }
        if case .banner(let bottom) = style {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = bottom ? .down : .up
            messageView.addGestureRecognizer(swipe)
        }
    }

    private func addDialog() {
        let scrim = UIButton(type: .custom, primaryAction: UIAction { [onClose] _ in onClose(.dismissed(.scrim)) })
        scrim.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        scrim.accessibilityIdentifier = "tranthor.scrim"
        // VoiceOver closes with the close button or the escape gesture.
        scrim.isAccessibilityElement = false
        scrim.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrim)
        view.addSubview(messageView)
        pin(scrim, to: view)
        let width = messageView.widthAnchor.constraint(equalToConstant: 360)
        width.priority = .required - 1
        NSLayoutConstraint.activate([
            width,
            messageView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            messageView.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            messageView.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -48),
            messageView.heightAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.heightAnchor, constant: -48),
        ])
    }

    private func addBanner(bottom: Bool) {
        let shadow = InAppPassthroughView()
        shadow.translatesAutoresizingMaskIntoConstraints = false
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.22
        shadow.layer.shadowRadius = 12
        shadow.layer.shadowOffset = CGSize(width: 0, height: 4)
        view.addSubview(shadow)
        shadow.addSubview(messageView)
        pin(messageView, to: shadow)
        let width = shadow.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -16)
        width.priority = .required - 1
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            width,
            shadow.widthAnchor.constraint(lessThanOrEqualToConstant: 600),
            shadow.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            shadow.heightAnchor.constraint(lessThanOrEqualTo: guide.heightAnchor, multiplier: 0.5),
            bottom ? shadow.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -8)
                   : shadow.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
        ])
    }

    /// Sizes a sheet or form sheet to its content. Call before presenting.
    func configurePresentation(width: CGFloat) {
        if case .fullscreen = style {
            modalPresentationStyle = .fullScreen
            return
        }
        let fitted = messageView.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        switch style {
        case .sheet:
            modalPresentationStyle = .pageSheet
            guard let sheet = sheetPresentationController else { return }
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = cornerRadius
            if #available(iOS 16.0, *) {
                sheet.detents = [.custom { context in min(fitted, context.maximumDetentValue) }]
            } else {
                sheet.detents = [.medium(), .large()]
            }
        case .formSheet:
            modalPresentationStyle = .formSheet
            preferredContentSize = CGSize(width: width, height: min(fitted, 640))
        case .dialog:
            modalPresentationStyle = .overFullScreen
            modalTransitionStyle = .crossDissolve
        case .fullscreen, .banner:
            break
        }
    }

    @objc private func swiped() { onClose(.dismissed(.swipe)) }

    // Escape on a hardware keyboard and VoiceOver's escape gesture dismiss.
    override func accessibilityPerformEscape() -> Bool {
        onClose(.dismissed(.back))
        return true
    }
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapePressed))]
    }
    @objc private func escapePressed() { onClose(.dismissed(.back)) }

    private func pin(_ child: UIView, to parent: UIView) {
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor), child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor), child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        ])
    }
}

/// Touches that land on it, rather than on something in it, go to whatever is behind.
final class InAppPassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// The window a banner lives in: it never takes the keyboard or VoiceOver's focus from the app.
final class InAppBannerWindow: UIWindow {
    override var canBecomeKey: Bool { false }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event), hit !== self else { return nil }
        return hit === rootViewController?.view ? nil : hit
    }
}
#endif
