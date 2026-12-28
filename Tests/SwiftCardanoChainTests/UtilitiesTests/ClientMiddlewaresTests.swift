import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing

@testable import SwiftCardanoChain

@Suite("Client middlewares")
struct ClientMiddlewaresTests {
    private let base = URL(string: "https://example.com")!
    private let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/x")

    /// Answers 429 to the first `busy` requests, then 200.
    private actor Server {
        private var busy: Int
        private(set) var seen = 0
        init(busy: Int) { self.busy = busy }

        func answer() -> (HTTPResponse, HTTPBody?) {
            seen += 1
            guard busy > 0 else { return (HTTPResponse(status: .ok), nil) }
            busy -= 1
            return (HTTPResponse(status: .tooManyRequests), nil)
        }
    }

    private func send(
        _ middleware: RateLimitMiddleware, _ server: Server, body: HTTPBody? = nil
    ) async throws -> Int {
        try await middleware.intercept(request, body: body, baseURL: base, operationID: "x") { _, _, _ in
            await server.answer()
        }.0.status.code
    }

    @Test("A 429 is waited out inside waiting(_:)")
    func waits() async throws {
        let server = Server(busy: 2)
        let middleware = RateLimitMiddleware(delays: [.milliseconds(5), .milliseconds(5), .milliseconds(5)])
        let status = try await RateLimitMiddleware.waiting { try await send(middleware, server) }
        #expect(status == 200)
        #expect(await server.seen == 3)
    }

    @Test("A 429 that does not end is returned once the attempts run out")
    func givesUp() async throws {
        let server = Server(busy: 100)
        let middleware = RateLimitMiddleware(delays: [.milliseconds(1), .milliseconds(1)])
        let status = try await RateLimitMiddleware.waiting { try await send(middleware, server) }
        #expect(status == 429)
        #expect(await server.seen == 3)
    }

    @Test("After one request ran out of attempts, the next are sent once each until one succeeds")
    func givesUpOnce() async throws {
        let server = Server(busy: 5)
        let middleware = RateLimitMiddleware(delays: [.milliseconds(1), .milliseconds(1)])
        let statuses = try await RateLimitMiddleware.waiting {
            var statuses: [Int] = []
            for _ in 0..<4 { statuses.append(try await send(middleware, server)) }
            return statuses
        }
        #expect(statuses == [429, 429, 429, 200])
        #expect(await server.seen == 6)
    }

    @Test("Any other request gets its 429 at once, and so does a body that can be sent only once")
    func notWaiting() async throws {
        let middleware = RateLimitMiddleware(delays: [.milliseconds(1)])
        let outside = Server(busy: 100)
        #expect(try await send(middleware, outside) == 429)
        #expect(await outside.seen == 1)

        let once = Server(busy: 100)
        let body = HTTPBody(AsyncStream<HTTPBody.ByteChunk> { $0.finish() }, length: .unknown)
        let status = try await RateLimitMiddleware.waiting { try await send(middleware, once, body: body) }
        #expect(status == 429)
        #expect(await once.seen == 1)
    }

    @Test("Retry-After is read as seconds or a date, up to the longest wait", arguments: [
        ("7", Duration.seconds(7)),
        ("0", nil),
        ("soon", nil),
        ("99999", RateLimitMiddleware.longestWait),
        ("Thu, 01 Jan 1970 00:00:30 GMT", .seconds(30)),
        ("Thu, 01 Jan 1970 00:00:00 GMT", nil),
    ])
    func retryAfter(_ value: String, _ expected: Duration?) throws {
        let response = HTTPResponse(
            status: .tooManyRequests, headerFields: [try #require(HTTPField.Name("Retry-After")): value])
        #expect(RateLimitMiddleware.retryAfter(response, now: Date(timeIntervalSince1970: 0)) == expected)
    }

    @Test("Koios paging parameters join the query a request already has")
    func paging() async throws {
        func path(_ start: String) async throws -> String? {
            let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: start)
            let seen = RequestLog()
            _ = try await KoiosPagingMiddleware.$parameters.withValue([("order", "a,b"), ("limit", "2")]) {
                try await KoiosPagingMiddleware().intercept(request, body: nil, baseURL: base, operationID: "x") {
                    request, _, url in
                    seen.append(SeenRequest(operationID: "x", request: request, body: nil, baseURL: url))
                    return (HTTPResponse(status: .ok), nil)
                }
            }
            return seen.all.first?.request.path
        }
        #expect(try await path("/x") == "/x?order=a,b&limit=2")
        #expect(try await path("/x?select=c") == "/x?select=c&order=a,b&limit=2")
    }
}
