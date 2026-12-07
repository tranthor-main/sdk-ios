import Foundation

/// Which links the SDK may open (in-app spec 3.1 and 8.2).
public enum InAppLinks {
    // Spec 3.1 names the first five; the others can also run script or show local content.
    private static let refused: Set<String> = ["javascript", "data", "file", "http", "intent", "vbscript", "blob", "about"]

    /// `https://` or an app scheme such as `shop://`, never a scheme that can run code, read files or leave TLS.
    public static func isSafe(_ url: String) -> Bool {
        // A URL parser strips tabs and newlines, so "java\tscript:" would pass a naive check and still run.
        guard !url.unicodeScalars.contains(where: {
            $0.properties.isWhitespace || $0.value <= 0x20 || (0x7F...0x9F).contains($0.value)
        }) else { return false }
        guard let match = url.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) else { return false }
        return !refused.contains(url[match].dropLast(3).lowercased())
    }

    /// Whether the SDK itself may open the link: safe, and starting with a prefix the app allowed. A prefix that is
    /// only a host, such as `https://shop.example.com`, does not allow `https://shop.example.com.evil.com`.
    public static func canOpen(_ url: String, allowedPrefixes: [String]) -> Bool {
        guard isSafe(url) else { return false }
        return allowedPrefixes.contains { prefix in
            guard !prefix.isEmpty, url.hasPrefix(prefix) else { return false }
            guard prefix.range(of: "^https://[^/?#]+\\z", options: [.regularExpression, .caseInsensitive]) != nil else { return true }
            let rest = url.dropFirst(prefix.count)
            return rest.isEmpty || "/?#".contains(rest[rest.startIndex])
        }
    }
}
