import Foundation
import TranthorSDK

/// One in-app message or content card, as the feed serves it. Text is plain text: draw it as text, never as markup.
public struct InAppItem: Sendable, Equatable, Identifiable {
    /// A message interrupts and is drawn over the app; a card lives in a list the app owns.
    public enum Kind: String, Sendable { case message, card }
    /// How a message is drawn.
    public enum Format: String, Sendable, CaseIterable {
        case modal, banner, fullscreen
        /// The workspace's own HTML, over the whole screen. Only the SDK's ready-made display draws it: in manual mode
        /// the server is not asked for it.
        case html
    }

    /// The server's id for this item.
    public let id: String
    /// Message or card.
    public let kind: Kind
    /// The message format; nil for a card, and for a format this SDK does not know.
    public let format: Format?
    /// Higher is shown first; the feed is already in that order.
    public let priority: Int
    /// A pinned card comes first in the card list.
    public let pinned: Bool
    /// Whether the card was marked read, here or on the server.
    public internal(set) var read: Bool
    /// When it was sent.
    public let createdAt: Date
    /// After this it is not shown, even from the cache.
    public let expiresAt: Date
    /// What to draw.
    public let content: InAppContent
    /// The brand colors and shape to draw it with.
    public let theme: InAppTheme
}

/// What a button or a tap does.
public enum InAppAction: Sendable, Equatable {
    /// Open a link, if the app handles it or allows its prefix.
    case url(String)
    /// Close the item.
    case dismiss
}

/// A button of a message or card.
public struct InAppButton: Sendable, Equatable, Identifiable {
    /// `primary` or `secondary`.
    public let id: String
    /// The label.
    public let label: String
    /// What a tap does.
    public let action: InAppAction
}

/// The image of an item.
public struct InAppImage: Sendable, Equatable {
    /// Where the image sits.
    public enum Placement: String, Sendable { case above, behind }
    /// Always `https`. The ready-made views load it only from `allowedImageHosts`; an app that draws items itself
    /// applies that list to this URL itself.
    public let url: URL
    /// The alternative text; empty hides the image from assistive technology.
    public let alt: String
    /// Above the text, or behind it under a dark gradient.
    public let placement: Placement
    /// The app's `allowedImageHosts`, which every view drawing this image keeps to. Nil allows any `https` host.
    var allowedHosts: [String]?
}

/// The text, image and actions of an item.
public struct InAppContent: Sendable, Equatable {
    /// How a modal is presented on a phone; on a tablet it is always a dialog.
    public enum Presentation: String, Sendable { case auto, sheet, dialog }
    /// Where a banner sits and when it closes itself.
    public struct Banner: Sendable, Equatable {
        /// The edge of the screen.
        public enum Position: String, Sendable { case top, bottom }
        /// The edge.
        public let position: Position
        /// Seconds until it closes itself (5 at least), or nil to stay.
        public let autoDismissSeconds: Double?
    }

    /// The title.
    public let title: String?
    /// The body, with line breaks.
    public let body: String?
    /// The image.
    public let image: InAppImage?
    /// Up to two buttons.
    public let buttons: [InAppButton]
    /// The link a tap on the item itself opens.
    public let tapAction: String?
    /// The template's data entries, handed to the app untouched.
    public let data: [String: String]
    /// A modal's presentation.
    public let presentation: Presentation
    /// A banner's position and timing.
    public let banner: Banner?
    /// A card's category.
    public let category: String?
    /// The HTML of an `html` message, cleaned by the server; nil for every other item.
    let html: String?
}

/// The brand tokens of an item. A token the server did not send, or sent unreadably, is nil.
public struct InAppTheme: Sendable, Equatable {
    /// `#RGB` or `#RRGGBB`.
    public let background: String?
    /// `#RGB` or `#RRGGBB`.
    public let text: String?
    /// `#RGB` or `#RRGGBB`.
    public let buttonBackground: String?
    /// `#RGB` or `#RRGGBB`.
    public let buttonText: String?
    /// `#RGB` or `#RRGGBB`.
    public let secondaryButtonText: String?
    /// Points, 0 to 48.
    public let cornerRadius: Double?
    /// Used only when the app has registered a font of this name.
    public let fontFamily: String?

    init(background: String? = nil, text: String? = nil, buttonBackground: String? = nil, buttonText: String? = nil,
         secondaryButtonText: String? = nil, cornerRadius: Double? = nil, fontFamily: String? = nil) {
        self.background = background
        self.text = text
        self.buttonBackground = buttonBackground
        self.buttonText = buttonText
        self.secondaryButtonText = secondaryButtonText
        self.cornerRadius = cornerRadius
        self.fontFamily = fontFamily
    }
}

extension InAppItem {
    /// Reads one item of schema version 1. The server types `content` and `theme` as open objects, so everything the
    /// SDK draws is narrowed here: a value of the wrong shape is left out, and an unreadable item is nil.
    static func parse(_ value: JSONValue, imageHosts: [String]? = nil) -> InAppItem? {
        guard value["v"]?.number == 1,
              let id = text(value["id"]),
              let kind = value["kind"]?.string.flatMap(Kind.init),
              let expiresAt = value["expiresAt"]?.string.flatMap(parseDate) else { return nil }
        let priority = value["priority"]?.number ?? 0
        let format = kind == .message ? value["format"]?.string.flatMap(Format.init) : nil
        return InAppItem(
            id: id, kind: kind, format: format,
            priority: abs(priority) < 1_000_000 ? Int(priority) : 0,
            pinned: value["pinned"]?.bool == true, read: value["read"]?.bool == true,
            createdAt: value["createdAt"]?.string.flatMap(parseDate) ?? .distantPast, expiresAt: expiresAt,
            content: InAppContent.parse(value["content"], isHTML: format == .html, imageHosts: imageHosts), theme: InAppTheme.parse(value["theme"]))
    }
}

private func text(_ value: JSONValue?) -> String? {
    guard let string = value?.string, !string.isEmpty else { return nil }
    return string
}

/// The server writes `toISOString()`, with milliseconds; a date without them is read too.
func parseDate(_ value: String) -> Date? {
    (try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        ?? (try? Date(value, strategy: Date.ISO8601FormatStyle()))
}

extension InAppContent {
    static func parse(_ value: JSONValue?, isHTML: Bool, imageHosts: [String]?) -> InAppContent {
        let buttons = (value?["buttons"]?.array ?? []).compactMap { raw -> InAppButton? in
            guard let id = text(raw["id"]), let label = text(raw["label"]) else { return nil }
            if raw["action"]?["type"]?.string == "dismiss" { return InAppButton(id: id, label: label, action: .dismiss) }
            guard let url = link(raw["action"]) else { return nil }
            return InAppButton(id: id, label: label, action: .url(url))
        }
        var image: InAppImage?
        if let raw = value?["image"], let link = raw["url"]?.string, InAppLinks.isImage(link, allowedHosts: nil),
           let url = URL(string: link) {
            image = InAppImage(url: url, alt: text(raw["alt"]) ?? "",
                               placement: raw["placement"]?.string == "behind" ? .behind : .above, allowedHosts: imageHosts)
        }
        var banner: Banner?
        if let raw = value?["banner"], raw.object != nil {
            let seconds = raw["autoDismissSeconds"]?.number
            banner = Banner(position: raw["position"]?.string == "bottom" ? .bottom : .top,
                            autoDismissSeconds: seconds.flatMap { $0 > 0 && $0.isFinite ? min(max(5, $0), 3600) : nil })
        }
        var data: [String: String] = [:]
        for (key, entry) in value?["data"]?.object ?? [:] { data[key] = entry.string }
        return InAppContent(
            title: text(value?["title"]), body: text(value?["body"]), image: image, buttons: Array(buttons.prefix(2)),
            tapAction: link(value?["tapAction"]), data: data,
            presentation: value?["modal"]?["presentation"]?.string.flatMap(Presentation.init) ?? .auto,
            banner: banner, category: text(value?["card"]?["category"]), html: isHTML ? text(value?["html"]) : nil)
    }

    /// The link of a `url` action. An unsafe one is kept so a tap on it is still reported; it is never opened.
    private static func link(_ action: JSONValue?) -> String? {
        action?["type"]?.string == "url" ? action?["url"]?.string : nil
    }
}

extension InAppTheme {
    static func parse(_ value: JSONValue?) -> InAppTheme {
        func color(_ token: String) -> String? {
            guard let color = value?[token]?.string,
                  color.range(of: "^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})\\z", options: .regularExpression) != nil else { return nil }
            return color
        }
        var cornerRadius: Double?
        if let radius = value?["cornerRadius"]?.number, radius.isFinite, radius >= 0 { cornerRadius = min(radius, 48) }
        var fontFamily: String?
        if let font = value?["fontFamily"]?.string,
           font.range(of: "^[A-Za-z0-9_ .'-]{1,100}\\z", options: .regularExpression) != nil { fontFamily = font }
        return InAppTheme(
            background: color("background"), text: color("text"), buttonBackground: color("buttonBackground"),
            buttonText: color("buttonText"), secondaryButtonText: color("secondaryButtonText"),
            cornerRadius: cornerRadius, fontFamily: fontFamily)
    }
}
