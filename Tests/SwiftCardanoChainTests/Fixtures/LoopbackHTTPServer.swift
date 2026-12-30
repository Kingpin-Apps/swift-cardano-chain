import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A small HTTP server on 127.0.0.1 that answers each request with raw text.
final class LoopbackHTTPServer: @unchecked Sendable {
    /// Takes the request head, returns the full response.
    typealias Answer = @Sendable (_ request: String) -> String

    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var received: [String] = []

    /// The request heads received so far.
    var requests: [String] { lock.withLock { received } }
    var url: String { "http://127.0.0.1:\(port)" }

    init(_ answer: @escaping Answer) throws {
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        let listener = socket(AF_INET, stream, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isListening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 16) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard listener >= 0, isListening else { throw POSIXError(.EADDRNOTAVAIL) }
        self.listener = listener
        port = UInt16(bigEndian: address.sin_port)

        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                defer { close(client) }
                #if canImport(Darwin)
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                #endif
                var head = [UInt8]()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while !String(decoding: head, as: UTF8.self).contains("\r\n\r\n") {
                    let count = read(client, &buffer, buffer.count)
                    guard count > 0 else { break }
                    head += buffer[..<count]
                }
                guard !head.isEmpty else { continue }
                let request = String(decoding: head, as: UTF8.self)
                self?.lock.withLock { self?.received.append(request) }
                var response = Array(answer(request).utf8)[...]
                while !response.isEmpty {
                    let count = response.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
                    guard count > 0 else { break }
                    response = response.dropFirst(count)
                }
            }
        }
    }

    deinit {
        shutdown(listener, Int32(SHUT_RDWR))
        close(listener)
    }

    static func response(_ status: String = "200 OK", headers: [String] = ["Content-Type: application/json"], body: String = "{}") -> String {
        (["HTTP/1.1 \(status)", "Content-Length: \(body.utf8.count)", "Connection: close"] + headers + ["", body])
            .joined(separator: "\r\n")
    }
}
