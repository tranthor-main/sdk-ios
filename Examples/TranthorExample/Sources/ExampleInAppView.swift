#if canImport(UIKit)
import SwiftUI
import TranthorInApp

/// In-app messages and content cards against a Tranthor API. Messages appear on their own, over any screen.
struct ExampleInAppView: View {
    @ObservedObject var model: ExampleInAppModel
    /// Opens the card list once connected (a launch with TRANTHOR_INAPP_SHOW=cards).
    var cardsAtLaunch = false
    @State private var showCards = false

    var body: some View {
        Form {
            Section("Tranthor API") {
                TextField("Host", text: $model.settings.host).keyboardType(.URL).accessibilityIdentifier("inAppHost")
                SecureField("Write key", text: $model.settings.writeKey).accessibilityIdentifier("inAppWriteKey")
                TextField("User ID (blank for an anonymous visitor)", text: $model.settings.userId)
                    .accessibilityIdentifier("inAppUserId")
                SecureField("Identity token (needed with a user ID)", text: $model.settings.token)
                    .accessibilityIdentifier("inAppToken")
                if let warning = model.settings.warning { Text(warning).font(.caption).foregroundColor(.orange) }
                Button(model.inApp == nil ? "Connect" : "Reconnect") { Task { await model.connect() } }
                    .disabled(model.connecting).accessibilityIdentifier("inAppConnect")
                Text(model.status).font(.caption).accessibilityIdentifier("inAppStatus")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            if let inApp = model.inApp {
                Section("Feed") {
                    Text("Messages waiting: \(model.messageCount)")
                    Button("Content cards: \(model.cardCount), unread \(model.unreadCount)") { showCards = true }
                        .accessibilityIdentifier("inAppCards")
                        .sheet(isPresented: $showCards) {
                            NavigationView {
                                TranthorContentCardList(inApp: inApp).navigationTitle("Content cards")
                                    .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { showCards = false } } }
                            }
                        }
                    Button("Refresh now") { Task { await model.refresh() } }
                    Button("Reset identity") { Task { await model.resetIdentity() } }
                    Button("Disconnect") { Task { await model.disconnect() } }
                    if !model.anonymousId.isEmpty {
                        Text("Anonymous ID: \(model.anonymousId)").font(.caption).textSelection(.enabled)
                    }
                }
                Section("Taps (https://tranthor.com links open; others are only listed)") {
                    if model.actions.isEmpty { Text("None") }
                    ForEach(Array(model.actions.enumerated()), id: \.offset) { _, line in Text(line).font(.caption) }
                }
            }
        }
        .navigationTitle("In-app")
        .task {
            guard model.connectsAtLaunch, model.inApp == nil else { return }
            await model.connect()
            if cardsAtLaunch { showCards = true }
        }
    }
}
#endif
