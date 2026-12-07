import Foundation
import TranthorSDK

/// 2026-12-07T10:00:00Z, the clock every test starts at.
let testNow = Date(timeIntervalSince1970: 1_796_637_600)

/// A feed item as the server serves it (spec 5.3), with fields replaced by `extra`.
func rawItem(_ id: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
    var item: [String: JSONValue] = [
        "v": 1, "id": .string(id), "kind": "message", "format": "modal", "priority": 0, "pinned": false, "read": false,
        "state": "pending", "createdAt": "2026-12-07T09:00:00.000Z", "expiresAt": "2026-12-21T09:00:00.000Z",
        "content": [
            "title": "Welcome, Sam", "body": "Your first order ships free this week.", "image": nil,
            "buttons": [
                ["id": "primary", "label": "Shop now", "action": ["type": "url", "url": "shop://sale"]],
                ["id": "secondary", "label": "Not now", "action": ["type": "dismiss"]]],
            "tapAction": nil, "data": ["campaign": "welcome"], "modal": ["presentation": "auto"], "banner": nil, "card": nil],
        "theme": ["background": "#FFFFFF", "text": "#111111", "buttonBackground": "#C8A24B", "buttonText": "#FFFFFF",
                  "secondaryButtonText": "#C8A24B", "cornerRadius": 12, "fontFamily": "Inter"]]
    for (key, value) in extra { item[key] = value }
    return .object(item)
}

func rawCard(_ id: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
    var all: [String: JSONValue] = ["kind": "card", "format": nil]
    for (key, value) in extra { all[key] = value }
    return rawItem(id, all)
}
