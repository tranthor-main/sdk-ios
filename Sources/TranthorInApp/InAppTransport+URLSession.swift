import Foundation
import TranthorSDK

/// The in-app API over URLSession. Redirects are not followed: the write key and token go only to the host given.
final class InAppURLSessionTransport: NSObject, InAppTransport, URLSessionTaskDelegate, Sendable {
    private let session: URLSession

    override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
        super.init()
    }

    func post(_ request: InAppRequest) async throws -> InAppResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: urlRequest, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return InAppResponse(status: http.statusCode, body: try? JSONDecoder().decode(JSONValue.self, from: data),
                             retryAfter: Self.retryAfter(http.value(forHTTPHeaderField: "Retry-After")))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }

    /// Delay-seconds only, and at most an hour.
    static func retryAfter(_ value: String?) -> Double? {
        guard let value, !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let seconds = Double(value), seconds > 0 else { return nil }
        return min(seconds, 3600)
    }
}
