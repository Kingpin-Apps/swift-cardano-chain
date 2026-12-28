import Foundation
import HTTPTypes
import OpenAPIRuntime

/// A canned response for one operation.
struct MockRoute: Sendable {
    var status: Int = 200
    var body: String
    var contentType: String? = "application/json"

    static func json(_ body: String, status: Int = 200) -> MockRoute {
        MockRoute(status: status, body: body)
    }

    /// A JSON file under `data/`.
    static func file(_ path: String) -> MockRoute {
        let url = Bundle.module.url(forResource: path, withExtension: "json", subdirectory: "data")!
        return MockRoute(body: String(decoding: try! Data(contentsOf: url), as: UTF8.self))
    }

    /// A status with an empty body, as some providers send for "not found".
    static func empty(status: Int) -> MockRoute {
        MockRoute(status: status, body: "", contentType: nil)
    }
}

/// A request the transport saw.
struct SeenRequest: Sendable {
    var operationID: String
    var request: HTTPRequest
    var body: Data?
    var baseURL: URL

    var url: URL? {
        URL(string: baseURL.absoluteString + (request.path ?? ""))
    }

    func query(_ name: String) -> String? {
        url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first { $0.name == name }?.value
    }
}

/// Every request a ``MockRouteTransport`` saw, in order.
final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [SeenRequest] = []

    func append(_ entry: SeenRequest) { lock.withLock { entries.append(entry) } }
    var all: [SeenRequest] { lock.withLock { entries } }
    func first(_ operationID: String) -> SeenRequest? { all.first { $0.operationID == operationID } }
}

/// A transport for any generated OpenAPI client that answers each operation ID
/// with a canned response and records the requests. An operation with no route
/// fails the request, so a test sees which call it did not expect.
struct MockRouteTransport: ClientTransport {
    var routes: [String: MockRoute]
    var log = RequestLog()
    /// Answers that depend on the request, such as one page of a list. `nil` falls back to
    /// ``routes``.
    var answer: (@Sendable (SeenRequest) -> MockRoute?)?

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var data: Data?
        if let body { data = try await Data(collecting: body, upTo: 1 << 20) }
        let seen = SeenRequest(operationID: operationID, request: request, body: data, baseURL: baseURL)
        log.append(seen)
        guard let route = answer?(seen) ?? routes[operationID] else {
            throw MockRouteError.noRoute(operationID)
        }
        var fields = HTTPFields()
        if let contentType = route.contentType { fields[.contentType] = contentType }
        return (
            HTTPResponse(status: .init(code: route.status), headerFields: fields),
            route.body.isEmpty ? nil : HTTPBody(Data(route.body.utf8))
        )
    }
}

enum MockRouteError: Error {
    case noRoute(String)
}

/// A value that a test changes while a transport reads it.
final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
