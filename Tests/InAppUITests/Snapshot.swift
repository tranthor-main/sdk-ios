import UIKit
import XCTest

/// A small image comparison, so the package takes no snapshot dependency. References live beside this file; they are
/// made on the simulator the scripts use (iPhone 17, iOS 27.0).
@MainActor
enum Snapshot {
    static var recording: Bool { ProcessInfo.processInfo.environment["TRANTHOR_RECORD_SNAPSHOTS"] == "1" }
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("__Snapshots__")

    /// Draws `view` in a window of `size` at 2x.
    static func image(of controller: UIViewController, size: CGSize) async throws -> UIImage {
        let window = UIWindow(windowScene: try activeScene())
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        // The pictures are of the views, so the device's status bar and home indicator are taken back out.
        let insets = window.safeAreaInsets
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: -insets.top, left: -insets.left, bottom: -insets.bottom, right: -insets.right)
        // SwiftUI lays out and draws on the next turns of the run loop.
        try await Task.sleep(nanoseconds: 300_000_000)
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    static func image(of view: UIView, width: CGFloat, height: CGFloat? = nil, maximumHeight: CGFloat = 760) async throws -> UIImage {
        let fitted = height ?? min(maximumHeight, view.systemLayoutSizeFitting(
            CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemGray3
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = CGRect(x: 0, y: 0, width: width, height: fitted)
        controller.view.addSubview(view)
        return try await image(of: controller, size: CGSize(width: width, height: fitted))
    }

    static func assert(_ image: UIImage, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let reference = folder.appendingPathComponent(name + ".png")
        let png = try XCTUnwrap(image.pngData())
        if recording {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: reference)
            XCTFail("Recorded \(name). Look at it, then run again to compare.", file: file, line: line)
            return
        }
        let actual = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".actual.png")
        guard let data = try? Data(contentsOf: reference), let expected = UIImage(data: data) else {
            try png.write(to: actual)
            XCTFail("No reference for \(name). Drawn: \(actual.path)", file: file, line: line)
            return
        }
        guard let difference = difference(expected, UIImage(data: png)!), difference <= 0.002 else {
            try png.write(to: actual)
            XCTFail("\(name) differs from its reference. Drawn: \(actual.path)", file: file, line: line)
            return
        }
    }

    /// The share of pixels that differ, or nil when the sizes do.
    static func difference(_ a: UIImage, _ b: UIImage) -> Double? {
        guard let a = a.cgImage, let b = b.cgImage, a.width == b.width, a.height == b.height else { return nil }
        let first = pixels(a), second = pixels(b)
        var different = 0
        for index in stride(from: 0, to: first.count, by: 4)
        where (0..<3).contains(where: { abs(Int(first[index + $0]) - Int(second[index + $0])) > 10 }) {
            different += 1
        }
        return Double(different) / Double(a.width * a.height)
    }

    private static func pixels(_ image: CGImage) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)
        buffer.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return buffer
    }
}
