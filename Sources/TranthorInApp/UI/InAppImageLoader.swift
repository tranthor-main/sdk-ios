#if canImport(UIKit)
import ImageIO
import UIKit

/// Downloads item images: https only, from the allowed hosts, at most 5 MB, decoded off the main thread.
final class InAppImageLoader: Sendable {
    static let maximumBytes = 5 * 1024 * 1024
    private let allowedHosts: [String]?
    private let configuration: URLSessionConfiguration

    private final class Cache: @unchecked Sendable {
        let images = NSCache<NSURL, UIImage>()
        init() { images.totalCostLimit = 30 * 1024 * 1024 }
    }
    private static let cache = Cache()

    init(allowedHosts: [String]?, configuration: URLSessionConfiguration = .ephemeral) {
        self.allowedHosts = allowedHosts
        self.configuration = configuration
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.httpCookieStorage = nil
    }

    private func permits(_ url: URL) -> Bool {
        InAppLinks.isImage(url.absoluteString, allowedHosts: allowedHosts)
    }

    func image(_ url: URL) async -> UIImage? {
        guard permits(url) else { return nil }
        if let cached = Self.cache.images.object(forKey: url as NSURL) { return cached }
        let download = Download(maximumBytes: Self.maximumBytes) { [self] in permits($0) }
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: url)
        // A caller that gave up (its card scrolled away, its message was taken down) stops the download.
        let data: Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                download.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, let data, let image = await Task.detached(operation: { Self.decode(data) }).value else { return nil }
        let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
        Self.cache.images.setObject(image, forKey: url as NSURL, cost: cost)
        return image
    }

    /// At most 2048 pixels on the long side, so a huge picture does not cost its full size in memory.
    private static func decode(_ data: Data) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2048]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let maximumBytes: Int
        private let permits: @Sendable (URL) -> Bool
        private var data = Data()
        /// Set before the task starts; the session's serial queue does everything else.
        var continuation: CheckedContinuation<Data?, Never>?

        init(maximumBytes: Int, permits: @escaping @Sendable (URL) -> Bool) {
            self.maximumBytes = maximumBytes
            self.permits = permits
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let ok = (response as? HTTPURLResponse).map { $0.statusCode == 200 } ?? false
            completionHandler(ok && response.expectedContentLength <= Int64(maximumBytes) ? .allow : .cancel)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            data.append(chunk)
            if data.count > maximumBytes { dataTask.cancel() }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.map(permits) == true ? request : nil)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            continuation?.resume(returning: error == nil && data.count <= maximumBytes && !data.isEmpty ? data : nil)
            continuation = nil
        }
    }
}
#endif
