import SwiftUI
import UIKit
import XCTest
import TranthorSDK
@testable import TranthorInApp

@MainActor
final class CardListTests: InAppTestCase {
    func testHalfVisibleMeansAtLeastHalfInsideTheList() {
        let list = CGRect(x: 0, y: 0, width: 390, height: 600)
        XCTAssertTrue(InAppVisibility.isHalfVisible(CGRect(x: 0, y: 100, width: 390, height: 200), in: list))
        XCTAssertTrue(InAppVisibility.isHalfVisible(CGRect(x: 0, y: 500, width: 390, height: 200), in: list))
        XCTAssertFalse(InAppVisibility.isHalfVisible(CGRect(x: 0, y: 501, width: 390, height: 200), in: list))
        XCTAssertFalse(InAppVisibility.isHalfVisible(CGRect(x: 0, y: 900, width: 390, height: 200), in: list))
        XCTAssertFalse(InAppVisibility.isHalfVisible(.zero, in: list))
    }

    func testTheListReportsShownAfterASecondOnScreenAndOnlyForWhatIsVisible() async throws {
        let h = harness()
        let cards = (0..<30).map { rawCard("c\($0)", ["createdAt": .string(String(format: "2026-12-06T10:%02d:00Z", 59 - $0))]) }
        h.api.answer("feed", feed(cards))
        h.api.answer("events", .offline)
        try await h.start(InAppConfiguration(autoDisplay: false))
        let window = UIWindow(windowScene: try activeScene())
        window.rootViewController = UIHostingController(rootView: TranthorContentCardList(inApp: h.inApp))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 500_000_000)
        var pending = await h.inApp.pendingReportCount
        XCTAssertEqual(pending, 0, "Not before a second")
        try await Task.sleep(nanoseconds: 1_500_000_000)
        pending = await h.inApp.pendingReportCount
        XCTAssertGreaterThan(pending, 0)
        XCTAssertLessThan(pending, 30)
    }
}

@MainActor
final class ImageLoaderTests: XCTestCase {
    private func loader(hosts: [String]? = nil) -> InAppImageLoader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return InAppImageLoader(allowedHosts: hosts, configuration: configuration)
    }

    func testLoadsAnHttpsImage() async {
        StubProtocol.body = stubImage().pngData()!
        let image = await loader().image(URL(string: "https://cdn.example.com/a.png")!)
        XCTAssertNotNil(image)
    }

    func testRefusesHttpAndHostsNotAllowed() async {
        StubProtocol.body = stubImage().pngData()!
        let insecure = await loader().image(URL(string: "http://cdn.example.com/a.png")!)
        XCTAssertNil(insecure)
        let elsewhere = await loader(hosts: ["cdn.example.com"]).image(URL(string: "https://evil.example.net/a.png")!)
        XCTAssertNil(elsewhere)
        let allowed = await loader(hosts: ["CDN.example.com"]).image(URL(string: "https://cdn.example.com/a.png")!)
        XCTAssertNotNil(allowed)
    }

    func testRefusesMoreThan5MegabytesAndWhatIsNotAnImage() async {
        var large = stubImage().pngData()!
        large.append(Data(count: 5 * 1024 * 1024))
        StubProtocol.body = large
        let big = await loader().image(URL(string: "https://cdn.example.com/big.png")!)
        XCTAssertNil(big)
        StubProtocol.body = Data("not an image".utf8)
        let text = await loader().image(URL(string: "https://cdn.example.com/text.png")!)
        XCTAssertNil(text)
    }
}

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var body = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
