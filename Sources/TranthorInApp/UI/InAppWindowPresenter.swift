#if canImport(UIKit)
import CallKit
import PhotosUI
import UIKit

/// What the presenter asks the device, so tests can answer for it.
struct InAppSystem {
    var isVoiceOverRunning: @MainActor () -> Bool
    var isReduceMotionEnabled: @MainActor () -> Bool
    var post: @MainActor (UIAccessibility.Notification, Any?) -> Void
    /// The scene a message can be shown in now, or nil while something is in the way.
    var windowScene: @MainActor () -> UIWindowScene?
    var loadImage: @MainActor (URL) async -> UIImage?
    var sleep: @MainActor (Double) async throws -> Void
    var notifications = NotificationCenter.default
    /// An incoming or ongoing call can leave the app active, so it is asked about separately.
    var isOnCall: @MainActor () -> Bool = { calls.calls.contains { !$0.hasEnded } }
    @MainActor private static let calls = CXCallObserver()
    /// An app can have several scenes: only the one with the message counts.
    var isActive: @MainActor (UIWindowScene) -> Bool = { $0.activationState == .foregroundActive }

    @MainActor static var live: InAppSystem { live(allowedImageHosts: nil) }

    @MainActor static func live(allowedImageHosts: [String]?) -> InAppSystem {
        let loader = InAppImageLoader(allowedHosts: allowedImageHosts)
        return InAppSystem(
            isVoiceOverRunning: { UIAccessibility.isVoiceOverRunning },
            isReduceMotionEnabled: { UIAccessibility.isReduceMotionEnabled },
            post: { UIAccessibility.post(notification: $0, argument: $1) },
            windowScene: { readyScene() },
            loadImage: { await loader.image($0) },
            sleep: { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) })
    }

    /// A foreground scene whose first screen is up, with no system alert, share sheet or picker over it. A permission
    /// prompt makes the app inactive, which waits too.
    @MainActor private static func readyScene() -> UIWindowScene? {
        let application = UIApplication.shared
        guard application.applicationState == .active else { return nil }
        for case let scene as UIWindowScene in application.connectedScenes where scene.activationState == .foregroundActive {
            let windows = scene.windows.filter { !$0.isHidden && $0.windowLevel == .normal }
            guard let window = windows.first(where: \.isKeyWindow) ?? windows.first,
                  var top = window.rootViewController, top.viewIfLoaded?.window != nil else { continue }
            while let next = top.presentedViewController { top = next }
            if top is UIAlertController || top is UIActivityViewController || top is UIImagePickerController
                || top is UIDocumentPickerViewController || top is PHPickerViewController { continue }
            return scene
        }
        return nil
    }
}

enum InAppTransition { case slide, fade }

/// Draws messages in a window of their own above the app's, at alert level, so any app architecture works.
@MainActor
final class InAppWindowPresenter: NSObject, InAppPresenting {
    private final class Session {
        let events: InAppPresentationEvents
        let isBanner: Bool
        let previousKeyWindow: UIWindow?
        let previousFocus: Any?
        var continuation: CheckedContinuation<InAppPresentation, Never>?
        var shown: Task<Void, Never>?
        var timer: Task<Void, Never>?
        var tappedOutside = false
        /// The app was away since the page was drawn. iOS may end the page then, and say so only once the app is back.
        var wasAway = false
        var lostPage = false

        init(events: InAppPresentationEvents, isBanner: Bool, previousKeyWindow: UIWindow?, previousFocus: Any?) {
            self.events = events
            self.isBanner = isBanner
            self.previousKeyWindow = previousKeyWindow
            self.previousFocus = previousFocus
        }

        @MainActor func reportShown() -> Task<Void, Never> {
            if let shown { return shown }
            let task = Task { [events] in await events.shown() }
            shown = task
            return task
        }
    }

    nonisolated var drawsHTML: Bool { true }
    private let system: InAppSystem
    private let allowedHosts: [String]?
    private(set) var window: UIWindow?
    private(set) var messageViewController: InAppMessageViewController?
    var messageView: InAppMessageView? { messageViewController?.messageView }
    private(set) var lastTransition: InAppTransition?
    private var session: Session?
    private var epoch = 0

    init(system: InAppSystem, allowedHosts: [String]? = nil) {
        self.system = system
        self.allowedHosts = allowedHosts
        super.init()
        system.notifications.addObserver(self, selector: #selector(sceneDisconnected(_:)),
                                         name: UIScene.didDisconnectNotification, object: nil)
        system.notifications.addObserver(self, selector: #selector(sceneEnteredBackground(_:)),
                                         name: UIScene.didEnterBackgroundNotification, object: nil)
        system.notifications.addObserver(self, selector: #selector(sceneActivated(_:)),
                                         name: UIScene.didActivateNotification, object: nil)
    }

    private func isOurs(_ notification: Notification) -> Bool {
        window?.windowScene.map { notification.object as? UIScene === $0 } ?? false
    }

    @objc private func sceneEnteredBackground(_ notification: Notification) {
        if isOurs(notification) { session?.wasAway = true }
    }

    @objc private func sceneActivated(_ notification: Notification) {
        guard isOurs(notification), let session, session.lostPage else { return }
        drawAgain(session)
    }

    private func drawAgain(_ session: Session) {
        session.wasAway = false
        session.lostPage = false
        messageViewController?.htmlView?.reload()
    }

    /// An empty screen is no message: it goes without a report, since nobody closed it. A page that ended while the app
    /// was away is drawn again, once.
    private func pageGone(_ session: Session) {
        guard self.session === session else { return }
        if let scene = window?.windowScene, !system.isActive(scene) {
            session.lostPage = true
        } else if session.wasAway {
            drawAgain(session)
        } else {
            dismiss()
        }
    }

    /// A closed window takes its message with it; without this the next one would wait for it for ever.
    @objc private func sceneDisconnected(_ notification: Notification) {
        if isOurs(notification) { dismiss() }
    }

    convenience init(allowedImageHosts: [String]?) {
        self.init(system: .live(allowedImageHosts: allowedImageHosts), allowedHosts: allowedImageHosts)
    }

    func present(_ item: InAppItem, events: InAppPresentationEvents) async -> InAppPresentation {
        guard session == nil, !system.isOnCall(), system.windowScene() != nil else { return .notReady }
        epoch += 1
        let mine = epoch
        var image: UIImage?
        var page: InAppHTMLPage?
        if item.format == .html {
            // Nothing else of an HTML message is drawn: without its HTML there is nothing to show.
            guard InAppHTML.canDraw(item.content.html) else { return .skipped }
            let html = InAppHTMLPage(buttons: item.content.buttons)
            page = html
            if let scene = system.windowScene() { html.webView.frame = scene.coordinateSpace.bounds }
            html.load(item.content.html ?? "", allowedHosts: allowedHosts)
            await html.ready(within: 10)
            if html.isGone { return .skipped }
        } else if let wanted = item.content.image {
            image = await system.loadImage(wanted.url)
            // Without its picture a message still says something, if it has words.
            if image == nil, item.content.title == nil, item.content.body == nil { return .skipped }
        }
        guard mine == epoch, session == nil, !system.isOnCall(), let scene = system.windowScene() else { return .notReady }
        return await withCheckedContinuation { continuation in
            show(item, image: image, page: page, in: scene, events: events, continuation: continuation)
        }
    }

    /// Takes down what is on screen without reporting.
    func dismiss() {
        epoch += 1
        guard let session else { return }
        self.session = nil
        session.timer?.cancel()
        tearDown(session)
        session.continuation?.resume(returning: .closed)
    }

    private func show(_ item: InAppItem, image: UIImage?, page: InAppHTMLPage?, in scene: UIWindowScene, events: InAppPresentationEvents,
                      continuation: CheckedContinuation<InAppPresentation, Never>) {
        let isBanner = item.format == .banner
        let keyWindow = scene.windows.first(where: \.isKeyWindow)
        let session = Session(events: events, isBanner: isBanner, previousKeyWindow: keyWindow,
                              previousFocus: UIAccessibility.focusedElement(using: .notificationVoiceOver))
        session.continuation = continuation
        self.session = session
        let reduceMotion = system.isReduceMotionEnabled()
        lastTransition = reduceMotion ? .fade : .slide

        let bounds = scene.coordinateSpace.bounds
        let pad = scene.traitCollection.userInterfaceIdiom == .pad
        let style: InAppMessageViewController.Style
        switch item.format {
        case .banner: style = .banner(bottom: item.content.banner?.position == .bottom)
        case .fullscreen, .html: style = .fullscreen
        case .modal, nil: style = pad ? .formSheet : item.content.presentation == .dialog ? .dialog : .sheet
        }
        let controller = InAppMessageViewController(
            item: item, style: style, image: image, textScale: inAppTextScale(for: scene.traitCollection),
            page: page,
            onGone: { [weak self, weak session] in
                guard let session else { return }
                self?.pageGone(session)
            },
            onClose: { [weak self, weak session] closing in
                guard let session else { return }
                self?.close(session, closing)
            })
        messageViewController = controller

        if isBanner {
            let window = InAppBannerWindow(windowScene: scene)
            window.windowLevel = .alert
            window.rootViewController = controller
            window.isHidden = false
            self.window = window
            window.layoutIfNeeded()
            let banner = controller.messageView.superview
            if reduceMotion {
                window.alpha = 0
            } else if let banner {
                let bottom = item.content.banner?.position == .bottom
                let distance = bottom ? window.bounds.maxY - banner.frame.minY : -banner.frame.maxY
                banner.transform = CGAffineTransform(translationX: 0, y: distance)
            }
            UIView.animate(withDuration: 0.3) {
                window.alpha = 1
                banner?.transform = .identity
            } completion: { [weak self] _ in
                self?.appeared(item, session)
            }
        } else {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert
            let host = UIViewController()
            host.view.backgroundColor = .clear
            window.rootViewController = host
            window.makeKeyAndVisible()
            self.window = window
            controller.configurePresentation(width: pad ? 440 : bounds.width)
            controller.presentationController?.delegate = self
            if reduceMotion {
                window.alpha = 0
                UIView.animate(withDuration: 0.25) { window.alpha = 1 }
            }
            host.present(controller, animated: !reduceMotion) { [weak self, weak controller] in
                controller?.becomeFirstResponder()
                // A tap on the dimmed app behind a sheet closes it; remember it to report why.
                if let self, let window = self.window {
                    let outside = UITapGestureRecognizer(target: self, action: #selector(self.tappedWindow(_:)))
                    outside.cancelsTouchesInView = false
                    outside.delegate = self
                    window.addGestureRecognizer(outside)
                }
                self?.appeared(item, session)
            }
        }
    }

    private func appeared(_ item: InAppItem, _ session: Session) {
        guard self.session === session else { return }
        _ = session.reportShown()
        if session.isBanner {
            // Announced, without moving focus.
            system.post(.announcement, [item.content.title, item.content.body].compactMap { $0 }.joined(separator: ". "))
            if let seconds = item.content.banner?.autoDismissSeconds {
                session.timer = Task { [weak self, weak session] in
                    guard let sleep = self?.system.sleep else { return }
                    do { try await sleep(seconds) } catch { return }
                    // Never while a screen reader is running.
                    guard let self, let session, !Task.isCancelled, !self.system.isVoiceOverRunning() else { return }
                    self.close(session, .dismissed(.auto))
                }
            }
        } else {
            system.post(.screenChanged, messageView?.titleLabel ?? messageView ?? messageViewController?.htmlView?.webView)
        }
    }

    private func close(_ session: Session, _ closing: InAppClosing, alreadyGone: Bool = false) {
        guard self.session === session else { return }
        session.timer?.cancel()
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, self.session === session else { return }
            self.session = nil
            // The window goes first, so whatever the app does with a tap is not hidden behind it.
            self.tearDown(session)
            let shown = session.reportShown()
            Task {
                await shown.value
                switch closing {
                case .dismissed(let reason): await session.events.dismissed(reason)
                case .tapped(let tap): await session.events.tapped(tap)
                }
                session.continuation?.resume(returning: .closed)
                session.continuation = nil
            }
        }
        guard let window, !alreadyGone else { finish(); return }
        let reduceMotion = system.isReduceMotionEnabled()
        UIView.animate(withDuration: 0.2) {
            if session.isBanner, !reduceMotion, let banner = self.messageView?.superview {
                let up = banner.frame.midY < window.bounds.midY
                banner.transform = CGAffineTransform(translationX: 0, y: up ? -banner.frame.maxY : window.bounds.maxY - banner.frame.minY)
            } else {
                window.alpha = 0
            }
        } completion: { _ in
            finish()
        }
    }

    private func tearDown(_ session: Session) {
        guard let window else { return }
        let wasKey = window.isKeyWindow
        window.isHidden = true
        window.rootViewController?.dismiss(animated: false)
        window.rootViewController = nil
        self.window = nil
        messageViewController = nil
        if wasKey { session.previousKeyWindow?.makeKey() }
        // Focus returns to where it was.
        if !session.isBanner { system.post(.screenChanged, session.previousFocus) }
    }

    @objc private func tappedWindow(_ recognizer: UITapGestureRecognizer) {
        guard let view = messageViewController?.view, !view.bounds.contains(recognizer.location(in: view)) else { return }
        session?.tappedOutside = true
    }
}

extension InAppWindowPresenter: UIAdaptivePresentationControllerDelegate, UIGestureRecognizerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard let session, presentationController.presentedViewController === messageViewController else { return }
        close(session, .dismissed(session.tappedOutside ? .scrim : .swipe), alreadyGone: true)
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif
