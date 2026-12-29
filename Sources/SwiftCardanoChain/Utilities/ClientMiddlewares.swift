import Foundation
import HTTPTypes
import OpenAPIRuntime
import Synchronization

/// Sends a fixed header with every request, unless its value is empty.
struct HeaderMiddleware: ClientMiddleware {
    let name: HTTPField.Name
    let value: String

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        if !value.isEmpty { request.headerFields[name] = value }
        return try await next(request, body, baseURL)
    }
}

/// Waits and asks again while a provider answers 429, too many requests.
///
/// Only inside ``waiting(_:)``, which the reads that take many requests use. Any
/// other request gets its 429 back at once.
///
/// When a request runs out of attempts, the middleware gives up for ``longestWait``, 120
/// seconds. That holds for every call of the context, as they share its client: until the
/// time is over or a request succeeds, each request is sent once, and a new call that meets
/// a 429 fails with it instead of trying again.
struct RateLimitMiddleware: ClientMiddleware {
    /// The wait before each new attempt after a 429 that names no time.
    static let delays: [Duration] = [1, 2, 4, 8, 16, 32, 60].map { .seconds($0) }
    /// The longest wait taken from a provider's `Retry-After`.
    static let longestWait: Duration = .seconds(120)

    @TaskLocal private static var waits = false

    /// Runs `operation` with its requests waiting out the provider's rate limit.
    static func waiting<T>(
        isolation: isolated (any Actor)? = #isolation, _ operation: () async throws -> T
    ) async rethrows -> T {
        try await $waits.withValue(true, operation: operation)
    }

    /// When the provider takes requests again. All requests share its limit, so all of them wait.
    private actor Gate {
        private var opens = ContinuousClock.now
        private var patience = ContinuousClock.now

        /// Whether a request has just run out of attempts. The ones after it are then sent
        /// once each: a list of reads that goes on without the one that failed must not wait
        /// the whole time again for every read.
        var gaveUp: Bool { ContinuousClock.now < patience }

        func answered(_ status: Int) {
            patience = .now + (status == 429 ? RateLimitMiddleware.longestWait : .zero)
        }

        func close(for wait: Duration) { opens = max(opens, .now + wait) }

        func pass() async throws {
            // Another request can put the time off while this one sleeps.
            while opens > .now { try await Task.sleep(until: opens, clock: .continuous) }
        }
    }

    private let gate = Gate()
    private let delays: [Duration]

    init(delays: [Duration] = Self.delays) {
        self.delays = delays
    }

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        // A body that can be read only once cannot be sent again.
        guard Self.waits, body.map({ $0.iterationBehavior == .multiple }) ?? true else {
            return try await next(request, body, baseURL)
        }
        for delay in delays {
            try await gate.pass()
            guard await !gate.gaveUp else { break }
            let (response, responseBody) = try await next(request, body, baseURL)
            guard response.status.code == 429 else { return (response, responseBody) }
            await gate.close(for: Self.retryAfter(response) ?? delay)
        }
        try await gate.pass()
        let last = try await next(request, body, baseURL)
        await gate.answered(last.0.status.code)
        return last
    }

    /// The wait a response's `Retry-After` asks for, in seconds or as an HTTP date.
    static func retryAfter(_ response: HTTPResponse, now: Date = Date()) -> Duration? {
        guard let name = HTTPField.Name("Retry-After"), let value = response.headerFields[name] else { return nil }
        let seconds: Double
        if let number = Double(value) {
            seconds = number
        } else {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(identifier: "GMT")
            format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            guard let date = format.date(from: value) else { return nil }
            seconds = date.timeIntervalSince(now)
        }
        guard seconds.isFinite, seconds > 0 else { return nil }
        return seconds >= 120 ? longestWait : .seconds(seconds)
    }
}

/// Adds PostgREST's paging parameters to the requests of a Koios client.
///
/// Koios answers with at most 1,000 rows and does not say when it left some out.
/// Its API document has no paging parameters, so ``KoiosChainContext`` adds them here.
///
/// A client you pass to ``KoiosChainContext`` needs this middleware too. Without it
/// a list of 1,000 rows or more throws, rather than coming back cut short.
public struct KoiosPagingMiddleware: ClientMiddleware {
    /// The parameters for the requests of the current task, already safe in a URL.
    @TaskLocal static var parameters: [(name: String, value: String)] = []

    public init() {}

    public func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        if !Self.parameters.isEmpty {
            let path = request.path ?? ""
            let query = Self.parameters.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
            request.path = path + (path.contains("?") ? "&" : "?") + query
        }
        return try await next(request, body, baseURL)
    }
}

/// Keeps the body of a reply that refuses a transaction, where the node's reason is.
///
/// The generated clients drop the body of a status that their API document gives no body
/// for, such as Koios's 400, and only name the type of an undocumented one. So the body is
/// read here, before the client sees the reply, and only inside ``submit(_:_:)``.
struct RefusalMiddleware: ClientMiddleware {
    /// The longest part of a body kept, in bytes.
    static let limit = 8 * 1024

    private final class Refusal: Sendable {
        let message = Mutex<String?>(nil)
    }

    @TaskLocal private static var refusal: Refusal?

    /// Sends a submission, and gives the error to throw should its response be a refusal.
    ///
    /// The error has the status and body of the reply. With a client that lacks this
    /// middleware it describes the response instead.
    static func submit<T>(
        _ what: String, isolation: isolated (any Actor)? = #isolation, _ operation: () async throws -> T
    ) async rethrows -> (response: T, refused: CardanoChainError) {
        let refusal = Refusal()
        let response = try await $refusal.withValue(refusal, operation: operation)
        return (response, .transactionFailed("\(what): \(refusal.message.withLock { $0 } ?? "\(response)")"))
    }

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, responseBody) = try await next(request, body, baseURL)
        guard let refusal = Self.refusal, response.status.kind != .successful else { return (response, responseBody) }
        var data = Data()
        if let responseBody { data = try await Data(collecting: responseBody, upTo: .max) }
        let text = data.isEmpty ? "<no body>" : String(decoding: data.prefix(Self.limit), as: UTF8.self)
        refusal.message.withLock { $0 = "Error code: \(response.status.code). Error message: \(text)" }
        return (response, responseBody == nil ? nil : HTTPBody(data))
    }
}
