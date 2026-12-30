import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession
import SwiftKoios
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The transport of the provider clients this package makes.
///
/// It is the clients' own guarded transport, which refuses a path value of `.` or `..`
/// and cleans a `Content-Type` that would stop the process. The guard also refuses a whole
/// reply that nests too deep, so ``JSONDepthMiddleware`` runs beneath it: a list of outputs
/// is then still read when one of them holds such a script.
func providerTransport() -> any ClientTransport {
    SwiftKoios.GuardedTransport(wrapping: DepthLimitedTransport(
        base: URLSessionTransport(configuration: .init(session: SameOriginRedirects.session))))
}

/// Another transport with ``JSONDepthMiddleware`` on its replies.
struct DepthLimitedTransport: ClientTransport {
    let base: any ClientTransport

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        try await JSONDepthMiddleware().intercept(
            request, body: body, baseURL: baseURL, operationID: operationID
        ) { request, body, baseURL in
            try await base.send(request, body: body, baseURL: baseURL, operationID: operationID)
        }
    }
}

/// Follows a redirect only on the same scheme, host and port, so a provider's API key
/// never reaches another server.
final class SameOriginRedirects: NSObject, URLSessionTaskDelegate {
    /// One session for all providers. It keeps no cache, which would not tell keys apart.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: SameOriginRedirects(), delegateQueue: nil)
    }()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let origin = Self.origin(task.originalRequest?.url)
        completionHandler(origin != nil && origin == Self.origin(request.url) ? request : nil)
    }

    private static func origin(_ url: URL?) -> [String]? {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        return [scheme, host, String(url.port ?? (scheme == "https" ? 443 : 80))]
    }
}
