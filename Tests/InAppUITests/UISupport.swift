import UIKit
import XCTest
import TranthorSDK
@testable import TranthorInApp

@MainActor
func activeScene() throws -> UIWindowScene {
    try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
}

/// Waits for UIKit to get somewhere; animations run in real time.
@MainActor
func eventually(_ what: String, timeout: Double = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { XCTFail("Timed out: \(what)"); throw CancellationError() }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

func item(_ id: String = "m1", format: String = "modal", content: [String: JSONValue] = [:],
          theme: [String: JSONValue]? = nil, extra: [String: JSONValue] = [:]) -> InAppItem {
    var fields: [String: JSONValue] = [
        "title": "Welcome, Sam", "body": "Your first order ships free this week.",
        "buttons": [["id": "primary", "label": "Shop now", "action": ["type": "url", "url": "shop://sale"]],
                    ["id": "secondary", "label": "Not now", "action": ["type": "dismiss"]]]]
    for (key, value) in content { fields[key] = value }
    var all: [String: JSONValue] = ["format": .string(format), "content": .object(fields),
                                    "theme": .object(theme ?? lightTheme)]
    for (key, value) in extra { all[key] = value }
    return InAppItem.parse(rawItem(id, all))!
}

let lightTheme: [String: JSONValue] = ["background": "#FFFFFF", "text": "#111111", "buttonBackground": "#C8A24B",
                                       "buttonText": "#111111", "secondaryButtonText": "#6B5518", "cornerRadius": 12]
/// Dark brand colors.
let darkTheme: [String: JSONValue] = ["background": "#101828", "text": "#F2F4F7", "buttonBackground": "#7F56D9",
                                      "buttonText": "#FFFFFF", "secondaryButtonText": "#D6BBFB", "cornerRadius": 20]

/// A drawn stand-in for a downloaded image, the same on every run.
@MainActor
func stubImage(width: CGFloat = 400, height: CGFloat = 240) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
        UIColor(red: 0.18, green: 0.45, blue: 0.70, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        UIColor(red: 0.95, green: 0.72, blue: 0.25, alpha: 1).setFill()
        context.cgContext.fillEllipse(in: CGRect(x: width * 0.58, y: height * 0.12, width: height * 0.5, height: height * 0.5))
    }
}

extension UIView {
    func descendants<T: UIView>(_ type: T.Type) -> [T] {
        subviews.flatMap { ($0 as? T).map { [$0] } ?? [] } + subviews.flatMap { $0.descendants(type) }
    }
    func find(_ identifier: String) -> UIView? {
        accessibilityIdentifier == identifier ? self : subviews.lazy.compactMap { $0.find(identifier) }.first
    }
}
