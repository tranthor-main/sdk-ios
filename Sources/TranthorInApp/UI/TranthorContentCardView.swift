#if canImport(UIKit)
import SwiftUI
import UIKit

/// Replaces parts of a card's theme in the SwiftUI views. What is nil stays as the item says.
public struct TranthorInAppStyle: Sendable {
    /// The card's background.
    public var background: Color?
    /// Title and body.
    public var text: Color?
    /// The button's fill, and the unread dot.
    public var buttonBackground: Color?
    /// The button's label.
    public var buttonText: Color?
    /// Corner radius in points.
    public var cornerRadius: CGFloat?
    /// A font your app has registered.
    public var fontName: String?

    /// Creates a style that changes only what you pass.
    public init(background: Color? = nil, text: Color? = nil, buttonBackground: Color? = nil, buttonText: Color? = nil,
                cornerRadius: CGFloat? = nil, fontName: String? = nil) {
        self.background = background
        self.text = text
        self.buttonBackground = buttonBackground
        self.buttonText = buttonText
        self.cornerRadius = cornerRadius
        self.fontName = fontName
    }
}

/// One content card, drawn with its theme. It only draws and calls back: use ``TranthorContentCardList`` to have
/// reads, taps, dismissals and "shown" recorded, or call ``TranthorInApp`` from the callbacks.
public struct TranthorContentCardView: View {
    private let card: InAppItem
    private let style: TranthorInAppStyle
    private let onTap: (@MainActor () -> Void)?
    private let onButton: (@MainActor (InAppButton) -> Void)?
    private let preloaded: UIImage?
    @State private var downloaded: UIImage?
    @Environment(\.sizeCategory) private var sizeCategory

    /// Creates a card view. `onTap` is for a tap on the card itself.
    public init(card: InAppItem, style: TranthorInAppStyle = TranthorInAppStyle(),
                onTap: (@MainActor () -> Void)? = nil, onButton: (@MainActor (InAppButton) -> Void)? = nil) {
        self.init(card: card, image: nil, style: style, onTap: onTap, onButton: onButton)
    }

    init(card: InAppItem, image: UIImage?, style: TranthorInAppStyle = TranthorInAppStyle(),
         onTap: (@MainActor () -> Void)? = nil, onButton: (@MainActor (InAppButton) -> Void)? = nil) {
        self.card = card
        self.preloaded = image
        self.style = style
        self.onTap = onTap
        self.onButton = onButton
    }

    private var palette: InAppPalette { InAppPalette(card.theme) }
    private var image: UIImage? { preloaded ?? downloaded }
    private var behind: Bool { image != nil && card.content.image?.placement == .behind }
    private var textColor: Color { behind ? .white : style.text ?? Color(palette.text) }
    private var radius: CGFloat { style.cornerRadius ?? palette.cornerRadius }

    private func font(_ size: CGFloat, _ weight: UIFont.Weight) -> Font {
        let scale = inAppTextScale(for: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(sizeCategory)))
        return Font(inAppFont(style.fontName ?? palette.fontFamily, size: size * scale, weight: weight) as CTFont)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let image, !behind {
                Color.clear.frame(height: 160).overlay(picture(image)).clipped()
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let title = card.content.title {
                        Text(verbatim: title).font(font(17, .semibold)).accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: 0)
                    if !card.read {
                        Circle().fill(style.buttonBackground ?? Color(palette.buttonBackground)).frame(width: 9, height: 9)
                            .accessibilityElement().accessibilityLabel(Text("Unread"))
                    }
                }
                if let body = card.content.body {
                    Text(verbatim: body).font(font(15, .regular)).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(card.content.buttons) { button in
                    // The first button is filled; the others are plain, in the theme's secondary color, as on a message.
                    let primary = button.id == card.content.buttons.first?.id
                    Button { onButton?(button) } label: {
                        Text(verbatim: button.label)
                            .font(font(15, .semibold))
                            .foregroundColor(primary ? style.buttonText ?? Color(palette.buttonText)
                                             : behind ? .white : Color(palette.secondaryButtonText))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: radius)
                                .fill(primary ? style.buttonBackground ?? Color(palette.buttonBackground) : .clear))
                    }
                    .buttonStyle(.borderless)
                    .padding(.top, 4)
                }
            }
            .padding(16)
            .padding(.top, behind ? 110 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundColor(textColor)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius).stroke(Color.black.opacity(0.1)))
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
        .accessibilityElement(children: .contain)
        .inAppActivation(onTap)
        .task(id: card.content.image?.url) {
            downloaded = nil
            guard preloaded == nil, let wanted = card.content.image else { return }
            let loaded = await InAppImageLoader(allowedHosts: wanted.allowedHosts).image(wanted.url)
            // The row may show another card by now: its own task sets its picture.
            if !Task.isCancelled { downloaded = loaded }
        }
    }

    @ViewBuilder private var background: some View {
        if behind, let image {
            picture(image).overlay(LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.85)],
                                                  startPoint: .top, endPoint: .bottom))
        } else {
            style.background ?? Color(palette.background)
        }
    }

    /// Alt text speaks for the picture; without it the picture is hidden from assistive technology.
    private func picture(_ image: UIImage) -> some View {
        let alt = card.content.image?.alt ?? ""
        return Image(uiImage: image).resizable().scaledToFill()
            .accessibilityLabel(Text(verbatim: alt))
            .accessibilityHidden(alt.isEmpty)
    }
}

private extension View {
    /// The assistive "activate" action, only where a tap does something.
    @ViewBuilder func inAppActivation(_ onTap: (@MainActor () -> Void)?) -> some View {
        if let onTap { accessibilityAction { onTap() } } else { self }
    }
}
#endif
