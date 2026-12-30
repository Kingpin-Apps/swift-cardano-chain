import Foundation
import OpenAPIRuntime
import Testing
import struct SwiftBlockfrostAPI.Client
import enum SwiftBlockfrostAPI.LedgerJSON
import SwiftCardanoCore
@testable import SwiftCardanoChain

@Suite("Provider transport", .timeLimit(.minutes(1)))
struct ProviderTransportTests {
    private static let key = "dummy-key-for-tests"

    private func client(_ url: String) throws -> SwiftBlockfrostAPI.Client {
        SwiftBlockfrostAPI.Client(
            serverURL: try #require(URL(string: url)), transport: providerTransport(),
            middlewares: [HeaderMiddleware(name: .init("project_id")!, value: Self.key)])
    }

    private static func nested(_ depth: Int) -> String {
        String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    }

    @Test("The key does not follow a redirect to another server", arguments: ["301 Moved", "307 Temporary Redirect"])
    func crossOrigin(status: String) async throws {
        let other = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response() }
        let target = other.url
        let server = try LoopbackHTTPServer { _ in
            LoopbackHTTPServer.response(status, headers: ["Location: \(target)/stolen"])
        }
        _ = try? await client(server.url).getTxsHash(path: .init(hash: "00"))
        #expect(server.requests.count == 1)
        #expect(server.requests.first?.contains(Self.key) == true)
        #expect(other.requests.isEmpty)
    }

    @Test("A redirect on the same server is followed")
    func sameOrigin() async throws {
        let server = try LoopbackHTTPServer { request in
            request.contains("/moved")
                ? LoopbackHTTPServer.response()
                : LoopbackHTTPServer.response("307 Temporary Redirect", headers: ["Location: /moved"])
        }
        _ = try? await client(server.url).getTxsHash(path: .init(hash: "00"))
        #expect(server.requests.count == 2)
    }

    @Test("The contexts' own clients use it: Koios keeps its key from another server")
    func koiosContext() async throws {
        let other = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response() }
        let target = other.url
        let server = try LoopbackHTTPServer { _ in
            LoopbackHTTPServer.response("302 Found", headers: ["Location: \(target)/stolen"])
        }
        _ = try? await KoiosChainContext(apiKey: Self.key, network: .preview, basePath: server.url)
        #expect(server.requests.first?.contains(Self.key) == true)
        #expect(other.requests.isEmpty)
    }

    @Test("A path value of '..' is not sent")
    func dotSegment() async throws {
        let server = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response() }
        await #expect(throws: ClientError.self) { try await client(server.url).getTxsHash(path: .init(hash: "..")) }
        #expect(server.requests.isEmpty)
    }

    @Test("A repeated Content-Type parameter does not stop the process")
    func repeatedParameter() async throws {
        let server = try LoopbackHTTPServer { _ in
            LoopbackHTTPServer.response(headers: ["Content-Type: application/json; charset=utf-8; Charset=utf-8"])
        }
        _ = try? await client(server.url).getTxsHash(path: .init(hash: "00"))
        #expect(server.requests.count == 1)
    }

    /// The clients' own transport would refuse all of it, so one output could block a list.
    @Test("One value that nests too deep is cut, and the rest of the list is read", arguments: [65, 129, 5000])
    func deepValue(depth: Int) async throws {
        let server = try LoopbackHTTPServer { _ in
            LoopbackHTTPServer.response(body: #"[{"tx_hash":"aa","json_metadata":\#(Self.nested(depth))},{"tx_hash":"bb","json_metadata":7}]"#)
        }
        let transport = providerTransport()
        let (_, body) = try await transport.send(
            .init(method: .get, scheme: nil, authority: nil, path: "/"), body: nil,
            baseURL: #require(URL(string: server.url)), operationID: "a list")
        let data = try await Data(collecting: try #require(body), upTo: 1 << 20)
        let rows = try JSONDecoder().decode([[String: ChainJSON]].self, from: data)
        #expect(rows.count == 2)
        #expect(rows.last?["json_metadata"] == .number(7))
    }

    @Test("One script that nests too deep throws")
    func deepScript() async throws {
        let server = try LoopbackHTTPServer { _ in LoopbackHTTPServer.response(body: #"{"json":\#(Self.nested(129))}"#) }
        await #expect(throws: ClientError.self) {
            try await client(server.url).getScriptsScriptHashJson(path: .init(scriptHash: "00"))
        }
    }

    @Test("A number a client could not hold stays marked, and no reader takes it")
    func inexactNumber() throws {
        let text = #"{"n":1\#(String(repeating: "7", count: 60))}"#
        let json = ChainJSON(try JSONDecoder().decode(SwiftBlockfrostAPI.LedgerJSON.self, from: Data(text.utf8)))
        guard case .inexactNumber? = json["n"] else { return #expect(Bool(false), "\(json)") }
        #expect(throws: (any Error).self) { try LedgerValues.integer(json: json["n"], as: UInt64.self, "n") }
        #expect(throws: EncodingError.self) { try JSONEncoder().encode(json) }
    }

    @Test("Kupo: null is nothing found, and a malformed answer throws", arguments: [
        ("null", false), (#"{"foo":1}"#, true), (#"{"datum":5}"#, true), ("[]", true), (#""text""#, true),
    ])
    func kupoLookups(body: String, throwing: Bool) async throws {
        let server = try LoopbackHTTPServer { _ in
            LoopbackHTTPServer.response(headers: ["Content-Type: application/json;charset=utf-8"], body: body)
        }
        let context = try KupoChainContext(url: #require(URL(string: server.url)), network: .preview)
        let datum = DatumHash(payload: Data(repeating: 1, count: 32))
        let script = ScriptHash(payload: Data(repeating: 1, count: 28))
        if throwing {
            await #expect(throws: (any Error).self) { try await context.datumCBOR(hash: datum) }
            await #expect(throws: (any Error).self) { try await context.script(hash: script) }
        } else {
            #expect(try await context.datumCBOR(hash: datum) == nil)
            #expect(try await context.script(hash: script) == nil)
        }
        #expect(server.requests.count == 2)
    }
}
