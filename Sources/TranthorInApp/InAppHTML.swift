import Foundation

/// An HTML message: the document it is drawn in, and what a tap in it means. The server has already cleaned the HTML.
/// The message's own scripts never run; the SDK's bridge is the only script, in a JavaScript world of its own.
enum InAppHTML {
    /// HTML longer than this is not drawn: the server caps a message far below it.
    static let maximumLength = 256 * 1024

    /// What the bridge says happened.
    enum Event: Equatable {
        case close
        case tap(InAppMessageTap)
        case layout(Layout)
    }

    /// What the bridge measured once the message was laid out.
    struct Layout: Equatable {
        /// Whether the message has a close control a finger can reach now, so the SDK's own is not needed.
        let hasClose: Bool
        /// The colors at the message's top and bottom edge, to carry on behind the status bar and home indicator.
        let top: Color?
        let bottom: Color?
    }

    struct Color: Equatable {
        let red, green, blue: Double
    }

    static func canDraw(_ html: String?) -> Bool {
        guard let html else { return false }
        return !html.isEmpty && html.utf16.count <= maximumLength
    }

    /// The whole document. Its policy runs no script and connects nowhere; images and fonts load only from
    /// `allowedHosts`, or from any `https` host when that is nil, and a stylesheet only from a host the app named.
    static func document(_ html: String, allowedHosts: [String]?) -> String {
        let listed = (allowedHosts ?? [])
            .filter { $0.range(of: "^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?\\z", options: .regularExpression) != nil }
            .map { "https://\($0)" }.joined(separator: " ")
        let sources = allowedHosts == nil ? "https:" : listed.isEmpty ? "'none'" : listed
        let policy = ["default-src 'none'", "script-src 'none'", "style-src 'unsafe-inline'\(listed.isEmpty ? "" : " " + listed)",
                      "img-src \(sources)", "font-src \(sources)", "connect-src 'none'", "frame-src 'none'",
                      "form-action 'none'", "base-uri 'none'"].joined(separator: "; ")
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
            + "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
            + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, maximum-scale=1\">"
            + "<style>html,body{margin:0;min-height:100%;font-family:-apple-system,system-ui,sans-serif;"
            + "-webkit-text-size-adjust:100%;-webkit-touch-callout:none}</style></head><body>\(html)</body></html>"
    }

    /// Reads what the bridge posted; nil when it means nothing. A link the message names goes first, and is counted
    /// for its button only when that button goes somewhere too: one that just closes would count the tap as a
    /// dismissal. A marked button without a link does what that button does.
    static func event(_ message: [String: Any], buttons: [InAppButton]) -> Event? {
        switch message["action"] as? String {
        case "close": return .close
        case "layout":
            return .layout(Layout(hasClose: message["hasClose"] as? Bool == true, top: color(message["top"]), bottom: color(message["bottom"])))
        case "tap":
            let button = (message["button"] as? String).flatMap { id in buttons.first { $0.id == id } }
            if let link = message["link"] as? String, InAppLinks.isSafe(link) {
                guard let button, case .url = button.action else { return .tap(InAppMessageTap(link: link)) }
                return .tap(InAppMessageTap(button: button, link: link))
            }
            return button.map { .tap(InAppMessageTap(button: $0)) }
        default: return nil
        }
    }

    /// `rgb(1, 2, 3)`, as a computed style writes an opaque color.
    static func color(_ value: Any?) -> Color? {
        guard let text = value as? String, text.hasPrefix("rgb("), text.hasSuffix(")") else { return nil }
        let parts = text.dropFirst(4).dropLast().split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 3, parts.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return Color(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255)
    }

    static let bridgeName = "tranthor"

    /// Listens for taps on what the server marked, and on links, which never navigate by themselves. It keeps
    /// measuring the message while it is open, and tells what changed: a close control can come, go or be covered.
    static let bridge = """
    (function () {
      var post = function (message) { window.webkit.messageHandlers.tranthor.postMessage(message); };
      document.addEventListener("click", function (event) {
        var start = event.target && event.target.closest ? event.target : null;
        if (!start) return;
        var closer = start.closest('[data-tr-action="close"]');
        var button = start.closest("[data-tr-button]");
        var link = start.closest("[href]");
        if (!closer && !button && !link) return;
        event.preventDefault();
        event.stopPropagation();
        if (closer) return post({ action: "close" });
        var message = { action: "tap" };
        if (button) message.button = button.getAttribute("data-tr-button");
        if (link) message.link = link.getAttribute("href");
        post(message);
      }, true);
      function colorAt(x, y) {
        var color = null;
        for (var el = document.elementFromPoint(x, y); el; el = el.parentElement) {
          var style = getComputedStyle(el);
          if (Number(style.opacity) < 1) return null;
          if (color || style.backgroundColor === "rgba(0, 0, 0, 0)" && style.backgroundImage === "none") continue;
          if (style.backgroundImage !== "none" || !/^rgb\\(/.test(style.backgroundColor)) return null;
          color = style.backgroundColor;
        }
        return color;
      }
      function reachable(el) {
        var box = el.getBoundingClientRect();
        if (el.disabled || box.width < 16 || box.height < 16) return false;
        var x = box.left + box.width / 2, y = box.top + box.height / 2;
        if (x < 0 || y < 0 || x > innerWidth || y > innerHeight) return false;
        for (var up = el; up; up = up.parentElement) if (Number(getComputedStyle(up).opacity) < 0.1) return false;
        var hit = document.elementFromPoint(x, y);
        return Boolean(hit) && el.contains(hit);
      }
      var last = "";
      function measure() {
        var middle = innerWidth / 2;
        var message = {
          action: "layout",
          hasClose: Array.prototype.some.call(document.querySelectorAll('[data-tr-action="close"]'), reachable),
          top: colorAt(middle, 1),
          bottom: colorAt(middle, innerHeight - 2)
        };
        var now = JSON.stringify(message);
        if (now !== last) post(message);
        last = now;
      }
      measure();
      window.addEventListener("load", measure);
      window.addEventListener("resize", measure);
      setInterval(measure, 400);
    })();
    """
}
