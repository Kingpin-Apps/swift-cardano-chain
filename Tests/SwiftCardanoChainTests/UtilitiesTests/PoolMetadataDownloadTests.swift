import Foundation
import SwiftCardanoCore
import Testing

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

@testable import SwiftCardanoChain

/// A server on the loopback interface that answers one request with `document`, `pause`
/// apart from byte to byte.
final class LoopbackFileServer: Sendable {
    let port: UInt16
    private let listener: Int32

    init(document: Data, pause: useconds_t) throws {
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        let listener = socket(AF_INET, stream, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 4) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        try #require(ready)
        self.listener = listener
        port = UInt16(bigEndian: address.sin_port)

        Thread.detachNewThread {
            while true {
                let connection = accept(listener, nil, nil)
                guard connection >= 0 else { return }
                #if canImport(Darwin)
                var on: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                let flags: Int32 = 0
                #else
                let flags = Int32(MSG_NOSIGNAL.rawValue)
                #endif
                var request = [UInt8](repeating: 0, count: 4096)
                _ = recv(connection, &request, request.count, 0)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                    + "Content-Length: \(document.count)\r\nConnection: close\r\n\r\n"
                var bytes = Array(head.utf8)
                var open = send(connection, &bytes, bytes.count, flags) > 0
                for byte in document where open {
                    var byte = byte
                    open = send(connection, &byte, 1, flags) == 1
                    if pause > 0 { usleep(pause) }
                }
                close(connection)
            }
        }
    }

    deinit { close(listener) }
}

@Suite("Download of a pool's metadata file")
struct PoolMetadataDownloadTests {
    static let document = Data(
        #"{"name":"Pool","description":"A pool","ticker":"POOL","homepage":"https://example.com"}"#.utf8)

    private func metadata(pause: useconds_t, limit: Duration, strict: Bool) async throws -> PoolMetadata {
        let server = try LoopbackFileServer(document: Self.document, pause: pause)
        defer { withExtendedLifetime(server) {} }
        let hash = PoolMetadataHash(payload: Data(hex: "2d2cc657fd010b24a0a32841fb68a8d39df523fb8c14ebcf7ce53cf184cd5aa3"))
        return try await PoolMetadataDownload.$limit.withValue(limit) {
            try await PoolMetadataDownload.metadata(
                url: try Url("http://127.0.0.1:\(server.port)/m.json"), hash: hash, strict: strict)
        }
    }

    @Test("A file that arrives in time is read")
    func inTime() async throws {
        #expect(try await metadata(pause: 0, limit: .seconds(5), strict: true).ticker == "POOL")
    }

    @Test("A server that sends a byte at a time is given up on when the time is over", arguments: [true, false])
    func slow(strict: Bool) async throws {
        let start = ContinuousClock.now
        // 200 ms a byte: over 15 seconds for the whole file. The time allowed below is far from
        // both that and the limit, so that a busy machine does not fail the test.
        if strict {
            await #expect(throws: CardanoChainError.self) {
                _ = try await metadata(pause: 200_000, limit: .milliseconds(300), strict: true)
            }
        } else {
            let metadata = try await metadata(pause: 200_000, limit: .milliseconds(300), strict: false)
            #expect(metadata.ticker == nil)
            #expect(metadata.url != nil)
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test("A caller that gives up gets its cancellation, not a pool without metadata")
    func cancelled() async throws {
        let task = Task { try await metadata(pause: 50_000, limit: .seconds(10), strict: false) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}
