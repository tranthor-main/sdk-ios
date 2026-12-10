#if canImport(UIKit)
import SwiftUI
import UIKit

enum InAppVisibility {
    /// A card counts as seen when at least half of it is inside the list.
    static func isHalfVisible(_ card: CGRect, in list: CGRect) -> Bool {
        let seen = card.intersection(list)
        return card.height > 0 && !seen.isNull && seen.height >= card.height / 2
    }
}

/// The customer's content cards: pinned first, then newest. It reports a card shown after it has been half visible for
/// a second, marks it read when tapped, dismisses it on a swipe, and handles taps under the link rules. Pull to refresh.
public struct TranthorContentCardList: View {
    private let inApp: TranthorInApp
    private let style: TranthorInAppStyle
    @State private var cards: [InAppItem] = []
    /// False until the first read of the feed has ended, so "No messages yet" is not shown while it runs.
    @State private var loaded = false

    /// Creates the list for `inApp`.
    public init(inApp: TranthorInApp, style: TranthorInAppStyle = TranthorInAppStyle()) {
        self.inApp = inApp
        self.style = style
    }

    public var body: some View {
        let inApp = inApp
        InAppCardRows(
            cards: cards, style: style, showsEmpty: loaded, image: { _ in nil },
            onTap: { card in Task { await inApp.tap(card) } },
            onButton: { card, button in Task { await inApp.tap(card, button: button) } },
            onDismiss: { card in Task { await inApp.dismiss(card.id, reason: .swipe) } },
            onSeen: { card in Task { await inApp.reportShown(card.id) } })
        .task {
            for await snapshot in await inApp.updates() { cards = snapshot.cards }
        }
        .task {
            _ = await inApp.fetchCards()
            loaded = true
        }
        .refreshable { await inApp.refresh() }
    }
}

struct InAppCardRows: View {
    let cards: [InAppItem]
    let style: TranthorInAppStyle
    var showsEmpty = true
    let image: (InAppItem) -> UIImage?
    var onTap: @MainActor (InAppItem) -> Void = { _ in }
    var onButton: @MainActor (InAppItem, InAppButton) -> Void = { _, _ in }
    var onDismiss: @MainActor (InAppItem) -> Void = { _ in }
    var onSeen: @MainActor (InAppItem) -> Void = { _ in }

    var body: some View {
        GeometryReader { list in
            let frame = list.frame(in: .global)
            List {
                ForEach(cards) { card in
                    TranthorContentCardView(card: card, image: image(card), style: style,
                                            onTap: { onTap(card) }, onButton: { onButton(card, $0) })
                        .background(probe(card, in: frame))
                        .swipeActions {
                            Button(role: .destructive) { onDismiss(card) } label: { Label("Dismiss", systemImage: "xmark") }
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
            }
            .listStyle(.plain)
            .overlay {
                if cards.isEmpty, showsEmpty { Text("No messages yet").foregroundColor(.secondary) }
            }
        }
    }

    /// Reports a card once it has stayed half visible for a second while the app is in use.
    private func probe(_ card: InAppItem, in list: CGRect) -> some View {
        GeometryReader { row in
            let visible = InAppVisibility.isHalfVisible(row.frame(in: .global), in: list)
            Color.clear.task(id: visible) {
                guard visible else { return }
                // A second on screen with the app in use; if it was not, give it another.
                repeat {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                } while UIApplication.shared.applicationState != .active
                onSeen(card)
            }
        }
    }
}
#endif
