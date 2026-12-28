import Foundation
import HTTPTypes
import OpenAPIRuntime
import Synchronization

/// Replaces what is nested too deep in a JSON reply with `null`.
///
/// Whoever wrote a script, a datum or a metadata file chose how deep it nests, and the
/// decoders of free-form JSON call themselves for every level until the stack is full.
/// So the depth is limited on the text, before anything decodes it. Only the part that is
/// too deep is lost: a list of outputs is still read when one of them holds such a script.
struct JSONDepthMiddleware: ClientMiddleware {
    /// The deepest arrays and objects kept. A decoder on a thread of 512 KiB manages about 130.
    static let limit = 64

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var (response, responseBody) = try await next(request, body, baseURL)
        guard let responseBody, response.headerFields[.contentType]?.lowercased().contains("json") ?? true
        else { return (response, responseBody) }
        let data = try await Data(collecting: responseBody, upTo: .max)
        guard let pruned = Self.pruned(data) else { return (response, HTTPBody(data)) }
        response.headerFields[.contentLength] = nil
        return (response, HTTPBody(pruned))
    }

    /// `json` with `null` for every array and object deeper than `limit`, or `nil` when it
    /// has none.
    static func pruned(_ json: Data, limit: Int = Self.limit) -> Data? {
        let quote = UInt8(ascii: "\""), escape = UInt8(ascii: "\\")
        var output: [UInt8] = []
        var depth = 0, inString = false, escaped = false, found = false
        output.reserveCapacity(json.count)
        for byte in json {
            // The part left out ends with the bracket that closes it.
            let skipped = depth > limit
            if inString {
                if escaped { escaped = false } else if byte == escape { escaped = true } else if byte == quote { inString = false }
            } else {
                switch byte {
                case quote: inString = true
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                    if depth == limit + 1 {
                        found = true
                        output.append(contentsOf: Array("null".utf8))
                    }
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
            }
            if !skipped, depth <= limit { output.append(byte) }
        }
        return found ? Data(output) : nil
    }
}

/// Threads with room for decoding JSON as deep as `JSONDecoder` accepts, 512 levels.
///
/// ``JSONDepthMiddleware`` is only in the clients this package makes. A context can also be
/// given a client, whose replies are decoded as they came. The reads of scripts and outputs
/// run here, because the threads of Swift's own pool are too small for those.
final class DeepStack: TaskExecutor {
    /// Runs `operation`, and what it awaits, on these threads.
    static func run<T>(
        isolation: isolated (any Actor)? = #isolation, _ operation: () async throws -> T
    ) async rethrows -> T {
        try await withTaskExecutorPreference(shared, isolation: isolation, operation: operation)
    }

    private static let shared = DeepStack(threads: 4)
    /// A level takes about 4 KiB in a debug build.
    private static let stackSize = 16 << 20

    private let jobs = Mutex<[UnownedJob]>([])
    private let waiting = DispatchSemaphore(value: 0)

    private init(threads: Int) {
        for _ in 0..<threads {
            let thread = Thread { [self] in
                while true {
                    waiting.wait()
                    let job = jobs.withLock { $0.isEmpty ? nil : $0.removeFirst() }
                    job?.runSynchronously(on: asUnownedTaskExecutor())
                }
            }
            thread.name = "SwiftCardanoChain.DeepStack"
            thread.stackSize = Self.stackSize
            thread.start()
        }
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        jobs.withLock { $0.append(job) }
        waiting.signal()
    }
}
