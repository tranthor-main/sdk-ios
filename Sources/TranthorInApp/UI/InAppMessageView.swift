#if canImport(UIKit)
import UIKit

/// The content of one message in one layout. Everything is set as plain text.
final class InAppMessageView: UIView {
    enum Layout { case sheet, dialog, fullscreen, banner }

    struct Actions {
        var close: @MainActor () -> Void = {}
        var button: @MainActor (InAppButton) -> Void = { _ in }
        var tap: @MainActor () -> Void = {}
    }

    private let item: InAppItem
    private let layout: Layout
    private let textScale: CGFloat
    private let actions: Actions
    private let palette: InAppPalette
    /// The picture fills the background, under a dark gradient.
    private let behind: Bool
    private var textColor: UIColor { behind ? .white : palette.text }
    private(set) weak var titleLabel: UILabel?

    init(item: InAppItem, layout: Layout, image: UIImage?, textScale: CGFloat, actions: Actions) {
        self.item = item
        self.layout = layout
        self.textScale = textScale
        self.actions = actions
        palette = InAppPalette(item.theme)
        behind = image != nil && item.content.image?.placement == .behind
        super.init(frame: .zero)
        backgroundColor = palette.background
        clipsToBounds = true
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = layout == .banner ? "Alert" : "Dialog"
        switch layout {
        case .dialog, .banner: layer.cornerRadius = palette.cornerRadius
        case .sheet, .fullscreen: break
        }
        if behind, let image { addBackdrop(image) }
        if layout == .banner { buildBanner(image) } else { buildMessage(image) }
        if item.content.tapAction != nil {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(tapped))
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
    }

    required init?(coder: NSCoder) { nil }

    @objc func tapped() {
        if item.content.tapAction != nil { actions.tap() }
    }

    // MARK: - Layouts

    private func buildMessage(_ image: UIImage?) {
        let content = stack(.vertical, spacing: 0)
        if let image, !behind {
            let picture = imageView(image)
            let height = picture.heightAnchor.constraint(equalToConstant: layout == .fullscreen ? 300 : 170)
            height.priority = .required - 1
            height.isActive = true
            content.addArrangedSubview(picture)
        }
        let text = textStack(titleSize: layout == .fullscreen ? 26 : 20, bodySize: 16, trailingForClose: image == nil || behind)
        text.isLayoutMarginsRelativeArrangement = true
        text.directionalLayoutMargins = NSDirectionalEdgeInsets(top: image != nil && !behind ? 16 : 24, leading: 20, bottom: 4, trailing: 20)
        content.addArrangedSubview(text)

        let scroll = scrolling(content)
        let buttons = buttonStack(.vertical)
        buttons.isLayoutMarginsRelativeArrangement = true
        buttons.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: item.content.buttons.isEmpty ? 0 : 12, leading: 20, bottom: 16, trailing: 20)
        add(scroll)
        add(buttons)

        // A full screen keeps its content clear of the status bar; the others sit inside a presentation that does.
        let top: NSLayoutYAxisAnchor = layout == .dialog ? topAnchor : safeAreaLayoutGuide.topAnchor
        let bottom: NSLayoutYAxisAnchor = layout == .dialog ? bottomAnchor : safeAreaLayoutGuide.bottomAnchor
        let width = content.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        NSLayoutConstraint.activate([
            width,
            scroll.centerXAnchor.constraint(equalTo: centerXAnchor), buttons.centerXAnchor.constraint(equalTo: centerXAnchor),
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor), buttons.widthAnchor.constraint(equalTo: content.widthAnchor),
            fill(content.widthAnchor, widthAnchor),
            buttons.bottomAnchor.constraint(equalTo: bottom),
        ])
        if behind {
            // Text sits at the bottom, over the darkest part of the picture.
            scroll.topAnchor.constraint(greaterThanOrEqualTo: top, constant: 48).isActive = true
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor).isActive = true
            if layout != .fullscreen {
                let minimum = heightAnchor.constraint(greaterThanOrEqualToConstant: 380)
                minimum.priority = .defaultHigh
                minimum.isActive = true
            }
        } else {
            scroll.topAnchor.constraint(equalTo: top).isActive = true
            if layout == .fullscreen { scroll.bottomAnchor.constraint(lessThanOrEqualTo: buttons.topAnchor).isActive = true }
            else { scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor).isActive = true }
        }
        let close = closeButton()
        add(close)
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: top, constant: 6),
            close.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -6),
        ])
    }

    private func buildBanner(_ image: UIImage?) {
        let row = stack(.horizontal, spacing: 12)
        row.alignment = .top
        if let image, !behind {
            let picture = imageView(image)
            picture.layer.cornerRadius = 8
            NSLayoutConstraint.activate([picture.widthAnchor.constraint(equalToConstant: 48),
                                         picture.heightAnchor.constraint(equalToConstant: 48)])
            let holder = stack(.vertical, spacing: 0)
            holder.isLayoutMarginsRelativeArrangement = true
            holder.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 0, trailing: 0)
            holder.addArrangedSubview(picture)
            row.addArrangedSubview(holder)
        }
        let text = textStack(titleSize: 15, bodySize: 14, trailingForClose: false)
        text.isLayoutMarginsRelativeArrangement = true
        text.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 4, trailing: 0)
        row.addArrangedSubview(scrolling(text))
        row.addArrangedSubview(closeButton())

        let buttons = buttonStack(.horizontal)
        let all = stack(.vertical, spacing: 8)
        all.addArrangedSubview(row)
        if !item.content.buttons.isEmpty { all.addArrangedSubview(buttons) }
        add(all)
        NSLayoutConstraint.activate([
            all.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            all.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            all.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            all.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    // MARK: - Pieces

    private func textStack(titleSize: CGFloat, bodySize: CGFloat, trailingForClose: Bool) -> UIStackView {
        let text = stack(.vertical, spacing: 8)
        if let title = item.content.title {
            let label = label(title, size: titleSize, weight: .semibold, identifier: "tranthor.title")
            label.accessibilityTraits.insert(.header)
            titleLabel = label
            let row = stack(.horizontal, spacing: 0)
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: trailingForClose ? 32 : 0)
            row.addArrangedSubview(label)
            text.addArrangedSubview(row)
        }
        if let body = item.content.body {
            let label = label(body, size: bodySize, weight: .regular, identifier: "tranthor.body")
            if item.content.title == nil, trailingForClose {
                // With no title beside the close button, the body keeps clear of it.
                let row = stack(.horizontal, spacing: 0)
                row.isLayoutMarginsRelativeArrangement = true
                row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 32)
                row.addArrangedSubview(label)
                text.addArrangedSubview(row)
            } else {
                text.addArrangedSubview(label)
            }
        }
        return text
    }

    private func label(_ string: String, size: CGFloat, weight: UIFont.Weight, identifier: String) -> UILabel {
        let label = ActivatingLabel()
        label.text = string
        label.numberOfLines = 0
        // Text that does not fit scrolls; it is never squeezed.
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.font = inAppFont(palette.fontFamily, size: size * textScale, weight: weight)
        label.textColor = textColor
        label.accessibilityIdentifier = identifier
        if item.content.tapAction != nil {
            label.accessibilityTraits.insert(.link)
            label.activate = actions.tap
        }
        return label
    }

    private func buttonStack(_ axis: NSLayoutConstraint.Axis) -> UIStackView {
        let buttons = stack(axis, spacing: 8)
        if axis == .horizontal { buttons.distribution = .fillEqually }
        for (index, model) in item.content.buttons.enumerated() {
            var configuration = index == 0 ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
            let font = inAppFont(palette.fontFamily, size: (layout == .banner ? 14 : 16) * textScale, weight: .semibold)
            configuration.attributedTitle = AttributedString(model.label, attributes: AttributeContainer([.font: font]))
            configuration.titleAlignment = .center
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.cornerStyle = .fixed
            configuration.background.cornerRadius = palette.cornerRadius
            if index == 0 {
                configuration.baseBackgroundColor = palette.buttonBackground
                configuration.baseForegroundColor = palette.buttonText
            } else {
                configuration.baseForegroundColor = behind ? .white : palette.secondaryButtonText
            }
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [actions] _ in actions.button(model) })
            button.accessibilityIdentifier = "tranthor.button.\(model.id)"
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            buttons.addArrangedSubview(button)
        }
        return buttons
    }

    private func closeButton() -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        configuration.baseForegroundColor = textColor
        configuration.background.backgroundColor = behind ? UIColor.black.withAlphaComponent(0.45)
            : palette.background.withAlphaComponent(0.85)
        configuration.background.cornerRadius = 15
        configuration.background.backgroundInsets = NSDirectionalEdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [actions] _ in actions.close() })
        button.accessibilityLabel = "Close"
        button.accessibilityIdentifier = "tranthor.close"
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 44),
                                     button.heightAnchor.constraint(equalToConstant: 44)])
        return button
    }

    /// Alt text speaks for the picture; without it the picture is hidden from assistive technology.
    private func imageView(_ image: UIImage) -> UIImageView {
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        let alt = item.content.image?.alt ?? ""
        view.isAccessibilityElement = !alt.isEmpty
        view.accessibilityLabel = alt.isEmpty ? nil : alt
        view.accessibilityTraits = .image
        view.accessibilityIdentifier = "tranthor.image"
        view.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow - 1, for: .vertical)
        view.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        return view
    }

    private func addBackdrop(_ image: UIImage) {
        for view in [imageView(image), GradientView()] {
            add(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
    }

    /// As tall as its content when there is room, and scrolling when there is not.
    private func scrolling(_ content: UIView) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        // iOS 26 blurs what scrolls near an edge; here that would blur the title.
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scroll.topEdgeEffect.isHidden = true
            scroll.bottomEdgeEffect.isHidden = true
        }
        #endif
        scroll.addSubview(content)
        let natural = scroll.heightAnchor.constraint(equalTo: content.heightAnchor)
        natural.priority = .defaultHigh
        NSLayoutConstraint.activate([
            natural,
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        return scroll
    }

    private func stack(_ axis: NSLayoutConstraint.Axis, spacing: CGFloat) -> UIStackView {
        let stack = UIStackView()
        stack.axis = axis
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        // The constraints keep clear of the safe area; margins must not do it a second time.
        stack.insetsLayoutMarginsFromSafeArea = false
        return stack
    }

    private func add(_ view: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
    }

    private func fill(_ anchor: NSLayoutDimension, _ other: NSLayoutDimension) -> NSLayoutConstraint {
        let constraint = anchor.constraint(equalTo: other)
        constraint.priority = .required - 1
        return constraint
    }
}

extension InAppMessageView: UIGestureRecognizerDelegate {
    /// A tap on a button is that button's, not the message's.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view, current !== self {
            if current is UIControl { return false }
            view = current.superview
        }
        return true
    }
}

/// A label that does what a tap on the message does when VoiceOver activates it.
private final class ActivatingLabel: UILabel {
    var activate: (@MainActor () -> Void)?
    override func accessibilityActivate() -> Bool {
        guard let activate else { return false }
        activate()
        return true
    }
}

private final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        (layer as? CAGradientLayer)?.colors = [UIColor.black.withAlphaComponent(0.15).cgColor,
                                               UIColor.black.withAlphaComponent(0.55).cgColor,
                                               UIColor.black.withAlphaComponent(0.85).cgColor]
        (layer as? CAGradientLayer)?.locations = [0, 0.55, 1]
    }
    required init?(coder: NSCoder) { nil }
}
#endif
