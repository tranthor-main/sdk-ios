import Foundation
import TranthorInApp
import TranthorSDK

/// What the in-app screen connects with.
struct ExampleInAppSettings: Equatable {
    var host: String
    var writeKey: String
    var userId: String
    /// An identity token (a signed JWT). The screen does not save it; the SDK keeps it with its own state.
    var token: String

    init(environment: [String: String], savedHost: String?, savedUserId: String?, fallbackKey: String) {
        host = environment["TRANTHOR_INAPP_HOST"] ?? savedHost ?? "http://localhost:3001"
        writeKey = environment["TRANTHOR_INAPP_WRITE_KEY"] ?? fallbackKey
        userId = environment["TRANTHOR_INAPP_USER_ID"] ?? savedUserId ?? ""
        token = environment["TRANTHOR_INAPP_TOKEN"] ?? ""
    }

    var problem: String? {
        if writeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter the write key." }
        guard let url = URL(string: host), url.scheme == "http" || url.scheme == "https", url.host != nil else {
            return "The host is a URL, for example http://localhost:3001."
        }
        return nil
    }

    var warning: String? {
        !userId.isEmpty && token.isEmpty ? "A user ID needs an identity token: without one nothing is fetched." : nil
    }
}

/// The in-app screen: its own SDK and in-app client, apart from the events screen's.
@MainActor
final class ExampleInAppModel: ObservableObject {
    @Published var settings: ExampleInAppSettings
    @Published private(set) var inApp: TranthorInApp?
    @Published private(set) var connecting = false
    @Published private(set) var status = "Not connected"
    @Published private(set) var anonymousId = ""
    @Published private(set) var messageCount = 0
    @Published private(set) var cardCount = 0
    @Published private(set) var unreadCount = 0
    @Published private(set) var actions: [String] = []
    private var sdk: TranthorSDK?
    private var updates: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    /// Connects as soon as the screen opens, when the app was launched with a key for it.
    let connectsAtLaunch: Bool

    init(environment: [String: String] = ProcessInfo.processInfo.environment, fallbackKey: String = "") {
        settings = ExampleInAppSettings(environment: environment,
                                        savedHost: UserDefaults.standard.string(forKey: "inapp.host"),
                                        savedUserId: UserDefaults.standard.string(forKey: "inapp.userId"),
                                        fallbackKey: fallbackKey)
        connectsAtLaunch = environment["TRANTHOR_INAPP_WRITE_KEY"] != nil
    }

    func useKey(_ key: String) {
        if settings.writeKey.isEmpty { settings.writeKey = key }
    }

    func connect() async {
        guard !connecting else { return }
        // One snapshot: what is checked here is what connects, whatever is typed while the old client shuts down.
        let settings = settings
        if let problem = settings.problem { status = problem; return }
        connecting = true
        defer { connecting = false }
        await disconnect()
        defaults.set(settings.host, forKey: "inapp.host")
        defaults.set(settings.userId, forKey: "inapp.userId")
        do {
            let sdk = try await TranthorSDK.configure(Configuration(
                writeKey: settings.writeKey.trimmingCharacters(in: .whitespacesAndNewlines), host: settings.host,
                storageNamespace: "example-inapp"))
            self.sdk = sdk
            // Another person, or none, starts from a clean identity.
            if let current = await sdk.userId, current != settings.userId { try await sdk.reset() }
            try await signIn(sdk, settings)
            anonymousId = await sdk.anonymousId

            let inApp = await TranthorInApp(configuration: InAppConfiguration(
                // Short, so a second test message does not wait half a minute.
                minimumIntervalSeconds: 5,
                onAction: { [weak self] action, item in
                    self?.record(action, item)
                    return .notHandled
                },
                allowedLinkPrefixes: ["https://tranthor.com"]), sdk: sdk)
            self.inApp = inApp
            updates = Task { [weak self] in
                for await snapshot in await inApp.updates() {
                    self?.messageCount = snapshot.messages.count
                    self?.cardCount = snapshot.cards.count
                    self?.unreadCount = snapshot.unreadCount
                }
            }
            status = "Connected"
            await refresh()
        } catch {
            status = "Could not connect: \(error.localizedDescription)"
        }
    }

    static func describe(_ result: InAppRefreshResult) -> String {
        switch result {
        case .updated: "Connected: feed updated"
        case .unchanged: "Connected: feed unchanged"
        case .skipped(.identityTokenMissing): "Skipped: this user ID needs an identity token."
        case .skipped(let reason): "Skipped: \(reason)"
        case .failed(_, "in_app_disabled"): "In-app messaging is off for this workspace."
        case .failed(let status, let code):
            "Failed: \(status.map { "HTTP \($0)" } ?? "no connection")\(code.map { " \($0)" } ?? "")"
        }
    }

    func refresh() async {
        guard let inApp else { return }
        let result = await inApp.refresh()
        // Disconnected, or connected again, while the feed was being read: that status stands.
        if self.inApp === inApp { status = Self.describe(result) }
    }

    /// A new anonymous ID, so a message already seen here can show again. A set user ID is identified again afterwards.
    func resetIdentity() async {
        guard let sdk else { return }
        do {
            try await sdk.reset()
            try await signIn(sdk, settings)
            anonymousId = await sdk.anonymousId
            status = "Identity reset"
        } catch {
            status = "Could not reset: \(error.localizedDescription)"
        }
    }

    private func signIn(_ sdk: TranthorSDK, _ settings: ExampleInAppSettings) async throws {
        guard !settings.userId.isEmpty else { return }
        let token = settings.token.trimmingCharacters(in: .whitespacesAndNewlines)
        // A real app passes an `identityTokenProvider` to `Configuration` instead, so the token can be renewed.
        try await sdk.identify(userId: settings.userId, identityToken: token.isEmpty ? nil : token)
    }

    func disconnect() async {
        updates?.cancel()
        updates = nil
        await inApp?.shutdown()
        await sdk?.shutdown()
        inApp = nil
        sdk = nil
        messageCount = 0
        cardCount = 0
        unreadCount = 0
        status = "Not connected"
    }

    private func record(_ action: InAppAction, _ item: InAppItem) {
        let what: String
        switch action {
        case .url(let url): what = url
        case .dismiss: what = "dismiss"
        }
        actions.insert("\(item.content.title ?? item.id): \(what)", at: 0)
        actions = Array(actions.prefix(20))
    }
}
