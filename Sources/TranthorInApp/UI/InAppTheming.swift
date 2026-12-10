#if canImport(UIKit)
import UIKit

/// Dynamic type is followed up to 1.4x; beyond that text stays there and scrolls.
@MainActor func inAppTextScale(for traits: UITraitCollection) -> CGFloat {
    min(1.4, UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits) / 100)
}

/// The item's theme as colors, with fallbacks for what it leaves out.
struct InAppPalette {
    let background: UIColor
    let text: UIColor
    let buttonBackground: UIColor
    let buttonText: UIColor
    let secondaryButtonText: UIColor
    let cornerRadius: CGFloat
    let fontFamily: String?

    init(_ theme: InAppTheme) {
        background = UIColor(inAppHex: theme.background) ?? .white
        text = UIColor(inAppHex: theme.text) ?? UIColor(white: 17 / 255, alpha: 1)
        let button = UIColor(inAppHex: theme.buttonBackground) ?? UIColor(white: 17 / 255, alpha: 1)
        buttonBackground = button
        buttonText = UIColor(inAppHex: theme.buttonText) ?? (button.inAppLuminance > 0.179 ? .black : .white)
        secondaryButtonText = UIColor(inAppHex: theme.secondaryButtonText) ?? text
        cornerRadius = theme.cornerRadius.map { CGFloat($0) } ?? 12
        fontFamily = theme.fontFamily
    }
}

/// The brand font when the app has registered it, else the system font.
func inAppFont(_ family: String?, size: CGFloat, weight: UIFont.Weight) -> UIFont {
    guard let family, let base = UIFont(name: family, size: size) else { return .systemFont(ofSize: size, weight: weight) }
    guard weight >= .semibold, let bold = base.fontDescriptor.withSymbolicTraits(.traitBold) else { return base }
    return UIFont(descriptor: bold, size: size)
}

extension UIColor {
    /// `#RGB` or `#RRGGBB`.
    convenience init?(inAppHex hex: String?) {
        guard let hex, hex.hasPrefix("#") else { return nil }
        var digits = String(hex.dropFirst())
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var inAppLuminance: CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
#endif
