import PhotosUI
import UIKit
import XCTest
import TranthorSDK
@testable import TranthorInApp

/// The UIKit presenter: its own window, focus, VoiceOver, reduce motion and how each message closes.
@MainActor
final class PresenterTests: XCTestCase {
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        var all: [String] { lock.withLock { lines } }
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var events: InAppPresentationEvents {
            InAppPresentationEvents(shown: { self.add("shown") },
                                    tapped: { self.add("tapped \($0.link ?? $0.button?.id ?? "message")") },
                                    dismissed: { self.add("dismissed \($0.rawValue)") })
        }
    }

    /// Stands in for what the device says.
    @MainActor
    final class Device {
        var voiceOver = false
        var reduceMotion = false
        var ready = true
        var onCall = false
        var active = true
        var image: UIImage?
        var posted: [(UIAccessibility.Notification, Any?)] = []
        let center = NotificationCenter()
        private var timer: CheckedContinuation<Void, any Error>?
        var timedSeconds: Double?
        func fire() { timer?.resume(); timer = nil }
        func cancelTimer() { timer?.resume(throwing: CancellationError()); timer = nil }

        var system: InAppSystem {
            var system = InAppSystem.live
            system.notifications = center
            system.isOnCall = { self.onCall }
            system.isActive = { _ in self.active }
            system.isVoiceOverRunning = { self.voiceOver }
            system.isReduceMotionEnabled = { self.reduceMotion }
            system.post = { self.posted.append(($0, $1)) }
            system.windowScene = { self.ready ? try? activeScene() : nil }
            system.loadImage = { _ in self.image }
            system.sleep = { seconds in
                self.timedSeconds = seconds
                try await withCheckedThrowingContinuation { self.timer = $0 }
            }
            return system
        }
        var notifications: [UIAccessibility.Notification] { posted.map(\.0) }
    }

    private var device = Device()
    private var log = Log()
    private var presenter: InAppWindowPresenter!

    override func setUp() async throws {
        device = Device()
        log = Log()
        presenter = InAppWindowPresenter(system: device.system)
    }

    override func tearDown() async throws {
        presenter.dismiss()
        device.cancelTimer()
    }

    private func present(_ item: InAppItem) async throws -> Task<InAppPresentation, Never> {
        let events = log.events
        let presenter = presenter!
        let task = Task { await presenter.present(item, events: events) }
        // An HTML message may take 10 seconds to load, and the first web view of a run starts cold.
        try await eventually("shown", timeout: 15) { self.log.all.contains("shown") }
        return task
    }

    private func tap(_ identifier: String) throws {
        let button = try XCTUnwrap(presenter.messageView?.find(identifier) as? UIButton, identifier)
        button.sendActions(for: .touchUpInside)
    }

    private var keyWindow: UIWindow? { (try? activeScene())?.windows.first(where: \.isKeyWindow) }

    func testAModalOpensItsOwnWindowTakesFocusAndGivesItBack() async throws {
        let before = keyWindow
        let task = try await present(item())
        let window = try XCTUnwrap(presenter.window)
        XCTAssertEqual(window.windowLevel, .alert)
        XCTAssertTrue(window.isKeyWindow)
        XCTAssertTrue(device.notifications.contains(.screenChanged))
        XCTAssertTrue(try XCTUnwrap(presenter.messageViewController).view.accessibilityViewIsModal)
        try tap("tranthor.close")
        let result = await task.value
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(log.all, ["shown", "dismissed close_button"])
        XCTAssertNil(presenter.window)
        XCTAssertTrue(window.isHidden)
        XCTAssertTrue(keyWindow === before)
    }

    func testABannerNeverTakesFocusAndIsAnnounced() async throws {
        let before = keyWindow
        let task = try await present(item(format: "banner"))
        let window = try XCTUnwrap(presenter.window)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertTrue(keyWindow === before)
        XCTAssertEqual(device.notifications, [.announcement])
        XCTAssertEqual(device.posted.first?.1 as? String, "Welcome, Sam. Your first order ships free this week.")
        try tap("tranthor.close")
        _ = await task.value
        XCTAssertEqual(device.notifications, [.announcement], "Focus is not moved when it closes either")
    }

    func testABannerLetsTouchesThroughAroundIt() async throws {
        _ = try await present(item(format: "banner"))
        let window = try XCTUnwrap(presenter.window)
        let banner = try XCTUnwrap(presenter.messageView)
        let center = banner.convert(CGPoint(x: banner.bounds.midX, y: banner.bounds.midY), to: window)
        XCTAssertNotNil(window.hitTest(center, with: nil))
        XCTAssertNil(window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.midY), with: nil))
    }

    func testABottomBannerSitsAtTheBottom() async throws {
        _ = try await present(item(format: "banner", content: ["banner": ["position": "bottom"]]))
        let window = try XCTUnwrap(presenter.window)
        let banner = try XCTUnwrap(presenter.messageView)
        XCTAssertGreaterThan(banner.convert(banner.bounds, to: window).minY, window.bounds.midY)
    }

    func testAButtonTapClosesTheWindowBeforeTheAppActs() async throws {
        let presenter = presenter!, log = log
        let events = InAppPresentationEvents(
            shown: { log.add("shown") },
            tapped: { tap in await MainActor.run { log.add("tapped \(tap.button?.id ?? "") window \(presenter.window == nil ? "gone" : "up")") } },
            dismissed: { log.add("dismissed \($0.rawValue)") })
        let task = Task { await presenter.present(item(), events: events) }
        try await eventually("shown") { self.log.all.contains("shown") }
        try tap("tranthor.button.primary")
        _ = await task.value
        XCTAssertEqual(log.all, ["shown", "tapped primary window gone"])
    }

    func testEveryFormatClosesFromItsCloseButtonAndEscape() async throws {
        for format in ["modal", "banner", "fullscreen"] {
            log = Log()
            let task = try await present(item(format: format))
            XCTAssertTrue(try XCTUnwrap(presenter.messageViewController).accessibilityPerformEscape(), format)
            _ = await task.value
            XCTAssertEqual(log.all, ["shown", "dismissed back"], format)
        }
    }

    func testAPhoneDialogClosesOnItsScrim() async throws {
        let task = try await present(item(content: ["modal": ["presentation": "dialog"]]))
        let scrim = try XCTUnwrap(presenter.messageViewController?.view.find("tranthor.scrim") as? UIButton)
        scrim.sendActions(for: .touchUpInside)
        _ = await task.value
        XCTAssertEqual(log.all, ["shown", "dismissed scrim"])
    }

    func testABannerClosesItselfAfterItsTime() async throws {
        let task = try await present(item(format: "banner", content: ["banner": ["autoDismissSeconds": 8]]))
        try await eventually("timer") { self.device.timedSeconds == 8 }
        device.fire()
        _ = await task.value
        XCTAssertEqual(log.all, ["shown", "dismissed auto"])
    }

    func testABannerNeverClosesItselfWhileVoiceOverRuns() async throws {
        device.voiceOver = true
        _ = try await present(item(format: "banner", content: ["banner": ["autoDismissSeconds": 8]]))
        try await Task.sleep(nanoseconds: 100_000_000)
        device.fire()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(log.all, ["shown"])
        XCTAssertNotNil(presenter.window)
    }

    func testReduceMotionFadesInsteadOfSliding() async throws {
        for format in ["modal", "banner", "fullscreen"] {
            device.reduceMotion = true
            log = Log()
            let task = try await present(item(format: format))
            XCTAssertEqual(presenter.lastTransition, .fade, format)
            try tap("tranthor.close")
            _ = await task.value
        }
        device.reduceMotion = false
        log = Log()
        let task = try await present(item(format: "banner"))
        XCTAssertEqual(presenter.lastTransition, .slide)
        try tap("tranthor.close")
        _ = await task.value
    }

    func testWaitsWhenTheScreenIsNotReady() async throws {
        device.ready = false
        let result = await presenter.present(item(), events: log.events)
        XCTAssertEqual(result, .notReady)
        XCTAssertNil(presenter.window)
    }

    func testWaitsWhileACallIsGoingOn() async throws {
        device.onCall = true
        let result = await presenter.present(item(), events: log.events)
        XCTAssertEqual(result, .notReady)
        XCTAssertNil(presenter.window)
    }

    func testDoesNotCoverAnAlertOrAShareSheet() async throws {
        let scene = try XCTUnwrap(InAppSystem.live.windowScene(), "The test host's screen is ready")
        let root = try XCTUnwrap(scene.windows.first(where: \.isKeyWindow)?.rootViewController)
        for blocker in [UIAlertController(title: "Allow?", message: nil, preferredStyle: .alert),
                        UIActivityViewController(activityItems: ["x"], applicationActivities: nil),
                        PHPickerViewController(configuration: PHPickerConfiguration())] as [UIViewController] {
            await withCheckedContinuation { continuation in root.present(blocker, animated: false) { continuation.resume() } }
            XCTAssertNil(InAppSystem.live.windowScene(), String(describing: type(of: blocker)))
            await withCheckedContinuation { continuation in root.dismiss(animated: false) { continuation.resume() } }
        }
    }

    func testAnImageThatFailsIsLeftOutWhenThereIsText() async throws {
        let content: [String: JSONValue] = ["image": ["url": "https://c.example.com/a.png", "placement": "above"]]
        let task = try await present(item(content: content))
        XCTAssertNil(presenter.messageView?.find("tranthor.image"))
        try tap("tranthor.close")
        _ = await task.value
    }

    func testAnImageOnlyMessageWhoseImageFailsIsSkipped() async throws {
        let content: [String: JSONValue] = ["title": nil, "body": nil,
                                            "image": ["url": "https://c.example.com/a.png", "placement": "above"]]
        let result = await presenter.present(item(content: content), events: log.events)
        XCTAssertEqual(result, .skipped)
        XCTAssertEqual(log.all, [])
    }

    func testTakesTheMessageDownWhenItsSceneGoesAway() async throws {
        let task = try await present(item())
        let scene = try XCTUnwrap(presenter.window?.windowScene)
        device.center.post(name: UIScene.didDisconnectNotification, object: NSObject())
        XCTAssertNotNil(presenter.window, "Another scene closing changes nothing")
        device.center.post(name: UIScene.didDisconnectNotification, object: scene)
        try await eventually("taken down") { self.presenter.window == nil }
        let result = await task.value
        XCTAssertEqual(result, .closed)
        XCTAssertNil(presenter.window)
        XCTAssertEqual(log.all, ["shown"])
    }

    func testBeingTakenDownReportsNothingMore() async throws {
        let task = try await present(item())
        presenter.dismiss()
        let result = await task.value
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(log.all, ["shown"])
        XCTAssertNil(presenter.window)
    }

    // MARK: - HTML

    private func html(_ body: String) -> InAppItem { item(format: "html", content: ["html": .string(body)]) }
    private func click(_ id: String) async throws {
        let view = try XCTUnwrap(presenter.messageViewController?.htmlView)
        _ = try await view.webView.callAsyncJavaScript("document.getElementById(id).click(); return true", arguments: ["id": id],
                                                       in: nil, contentWorld: .defaultClient)
    }

    func testAnHTMLMessageKeepsInsideTheSafeAreaAndClosesFromItsOwnControl() async throws {
        let task = try await present(html("""
        <div style="height:100vh;background:#0b3d2e"><button id="c" data-tr-action="close" style="width:44px;height:44px">x</button></div>
        """))
        let window = try XCTUnwrap(presenter.window)
        let view = try XCTUnwrap(presenter.messageViewController?.htmlView)
        try await eventually("measured") { view.closeButton.isHidden && view.webView.scrollView.contentSize.height > 0 }
        XCTAssertEqual(view.webView.convert(view.webView.bounds, to: window).minY, window.safeAreaInsets.top, accuracy: 0.5)
        XCTAssertLessThanOrEqual(view.webView.scrollView.contentSize.height, view.webView.bounds.height + 0.5)
        XCTAssertFalse(view.webView.scrollView.bounces)
        try await Task.sleep(nanoseconds: 2_700_000_000)
        XCTAssertTrue(view.closeButton.isHidden, "The message has its own")
        try await click("c")
        let result = await task.value
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(log.all, ["shown", "dismissed close_button"])
        XCTAssertNil(presenter.window)
    }

    func testAnHTMLMessageWithoutACloseControlGetsTheSDKs() async throws {
        let task = try await present(html("<p>Hi</p>"))
        let view = try XCTUnwrap(presenter.messageViewController?.htmlView)
        try await eventually("close button") { !view.closeButton.isHidden }
        view.closeButton.sendActions(for: .touchUpInside)
        _ = await task.value
        XCTAssertEqual(log.all, ["shown", "dismissed close_button"])
    }

    func testATapThatDoesNothingBringsTheSDKsCloseButton() async throws {
        let task = try await present(html("""
        <button data-tr-action="close" style="width:44px;height:44px;opacity:.12">x</button><p id="t">Text</p>
        """))
        let view = try XCTUnwrap(presenter.messageViewController?.htmlView)
        try await Task.sleep(nanoseconds: 2_700_000_000)
        XCTAssertTrue(view.closeButton.isHidden)
        // A test cannot touch the screen: the page's part and the view's part of one tap, one after the other.
        try await click("t")
        XCTAssertEqual(log.all, ["shown"], "The page has nothing to say about it")
        let recognizer = try XCTUnwrap(view.gestureRecognizers?.first { $0 is UITapGestureRecognizer })
        XCTAssertFalse(recognizer.cancelsTouchesInView, "The page gets the touch too")
        view.tapped()
        try await eventually("close button") { !view.closeButton.isHidden }
        view.closeButton.sendActions(for: .touchUpInside)
        _ = await task.value
        XCTAssertEqual(log.all, ["shown", "dismissed close_button"])
    }

    func testATapInAnHTMLMessageClosesIt() async throws {
        let task = try await present(html("<a id=\"l\" href=\"shop://coats\">Coats</a>"))
        try await Task.sleep(nanoseconds: 500_000_000)
        try await click("l")
        _ = await task.value
        XCTAssertEqual(log.all, ["shown", "tapped shop://coats"])
    }

    func testAnHTMLMessageWhosePageIsGoneIsTakenDown() async throws {
        let task = try await present(html("<p>Hi</p>"))
        let web = try XCTUnwrap(presenter.messageViewController?.htmlView).webView
        web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
        try await eventually("taken down") { self.presenter.window == nil }
        let result = await task.value
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(log.all, ["shown"], "Nobody closed it")
    }

    /// The color on screen at a point of the message, as drawn.
    private func pixel(_ view: UIView, x: CGFloat, y: CGFloat) -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image.cgImage!, in: CGRect(x: -x, y: y - image.size.height + 1, width: image.size.width, height: image.size.height))
        }
        return bytes.prefix(3).map(Int.init)
    }

    func testAHeadersColorStaysOutOfTheTextBelowIt() async throws {
        let task = try await present(html("""
        <div style="height:80px;background:#0b3d2e"></div><p style="margin:60px 20px">Text on the message's own background</p>
        """))
        let view = try XCTUnwrap(presenter.messageViewController?.htmlView)
        try await eventually("the header's color behind the status bar") { pixel(view, x: 5, y: 5) == [11, 61, 46] }
        XCTAssertEqual(pixel(view, x: 5, y: view.safeAreaInsets.top + 40), [11, 61, 46], "the header")
        XCTAssertEqual(pixel(view, x: 5, y: view.safeAreaInsets.top + 120), [255, 255, 255], "below the header")
        presenter.dismiss()
        _ = await task.value
    }

    private func endPage() throws {
        let web = try XCTUnwrap(presenter.messageViewController?.htmlView).webView
        web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
    }

    private func leave() {
        device.active = false
        device.center.post(name: UIScene.didEnterBackgroundNotification, object: presenter.window?.windowScene)
    }
    private func comeBack() {
        device.active = true
        device.center.post(name: UIScene.didActivateNotification, object: presenter.window?.windowScene)
    }
    /// The bridge has measured the page after it was lost.
    private func drawnAgain() async throws {
        let view = try XCTUnwrap(presenter.messageViewController?.htmlView)
        try await eventually("drawn again") { view.page.layout != nil }
    }

    func testAFrozenAppThatHearsOfItsLostPageOnReturnDrawsItAgainOnce() async throws {
        let task = try await present(html("<p>Hi</p>"))
        leave()
        comeBack()
        try endPage()
        try await drawnAgain()
        try endPage()
        try await eventually("taken down") { self.presenter.window == nil }
        let result = await task.value
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(log.all, ["shown"])
    }

    func testAnotherSceneInTheBackgroundDoesNotCount() async throws {
        let task = try await present(html("<p>Hi</p>"))
        device.center.post(name: UIScene.didEnterBackgroundNotification, object: NSObject())
        try endPage()
        XCTAssertNil(presenter.window, "It ended in front of the person")
        let result = await task.value
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(log.all, ["shown"])
    }

    func testALostPageDoesNotTakeTheWayOutWithIt() async throws {
        let task = try await present(html("""
        <button data-tr-action="close" style="position:absolute;top:0;width:44px;height:44px">x</button>
        """))
        let view = try XCTUnwrap(presenter.messageViewController?.htmlView)
        XCTAssertTrue(view.closeButton.isHidden, "The message has its own")
        leave()
        comeBack()
        try endPage()
        XCTAssertFalse(view.closeButton.isHidden, "Until the message is drawn again")
        try await eventually("its own again") { view.closeButton.isHidden }
        presenter.dismiss()
        _ = await task.value
    }

    func testAnHTMLMessageWhosePageEndsInTheBackgroundIsThereAgainOnReturn() async throws {
        let task = try await present(html("""
        <button data-tr-action="close" style="position:absolute;top:0;width:44px;height:44px">x</button><a id="l" href="shop://coats">Coats</a>
        """))
        try await Task.sleep(nanoseconds: 500_000_000)
        leave()
        try endPage()
        XCTAssertNotNil(presenter.window, "the message waits")
        comeBack()
        try await drawnAgain()
        try await click("l")
        let result = await task.value
        XCTAssertEqual(result, .closed)
        XCTAssertEqual(log.all, ["shown", "tapped shop://coats"])
    }

    func testAnHTMLMessageWithoutHTMLIsSkipped() async throws {
        let result = await presenter.present(item(format: "html"), events: log.events)
        XCTAssertEqual(result, .skipped)
        XCTAssertEqual(log.all, [])
    }
}
