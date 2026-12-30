import Foundation
import HTTPTypes
import OpenAPIRuntime
import SwiftBlockfrostAPI
import SwiftCardanoCore
import SwiftIagonInsightAPI
import SwiftKoios
import SwiftNexusAPI
import SwiftYaciAPI
import Testing

@testable import SwiftCardanoChain

private let testnetAddress =
    "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"
private let mainnetAddress = "addr1wxth3mxy0vsh8a5eyjn36e7a9x8vw02rcjeutmqc4yyll2qj38q0l"

/// The requests that read a reference script.
private enum Route: String, CaseIterable {
    case info, transaction, json, scriptCBOR
}

/// A backend whose UTxO rows name reference scripts by hash, answered by one closure.
private enum Backend: String, CaseIterable, CustomTestStringConvertible {
    case blockfrost, iagon, koios, yaci

    var testDescription: String { rawValue }

    var address: String { self == .iagon ? mainnetAddress : testnetAddress }

    /// The operation of each route, for those the backend uses for a native script.
    var routes: [Route: String] {
        switch self {
        case .blockfrost:
            [.info: "get/scripts/{script_hash}", .transaction: "get/txs/{hash}/cbor",
             .json: "get/scripts/{script_hash}/json"]
        case .iagon:
            [.info: SwiftIagonInsightAPI.Operations.GetScriptsScriptHash.id,
             .transaction: SwiftIagonInsightAPI.Operations.GetTxsTxHashCbor.id,
             .json: SwiftIagonInsightAPI.Operations.GetScriptsScriptHashJson.id]
        case .koios:
            [.transaction: "tx_cbor"]
        case .yaci:
            [.info: "getScriptByHash", .scriptCBOR: "getScriptCborByHash", .json: "getScriptJsonByHash"]
        }
    }

    private var list: String {
        switch self {
        case .blockfrost: "get/addresses/{address}/utxos"
        case .iagon: SwiftIagonInsightAPI.Operations.GetUtxosAddressAddress.id
        case .koios: "address_utxos"
        case .yaci: "getUtxos_1"
        }
    }

    /// The list of `outputs`: transaction id, script hash, and the script's JSON for Koios.
    private func rows(_ outputs: [(tx: String, hash: String?, json: String)]) -> String {
        let rows = outputs.map { tx, hash, json in
            switch self {
            case .blockfrost:
                #"{"address":"\#(address)","tx_hash":"\#(tx)","tx_index":0,"output_index":0,"amount":[{"unit":"lovelace","quantity":"1200000"}],"block":"b","data_hash":null,"inline_datum":null,"reference_script_hash":\#(hash.map { "\"\($0)\"" } ?? "null")}"#
            case .iagon:
                #"{"transaction_id":"\#(tx)","output_index":0,"address":"\#(address)","value":{"lovelace":1200000}\#(hash.map { #","script_hash":"\#($0)""# } ?? "")}"#
            case .koios:
                #"{"tx_hash":"\#(tx)","tx_index":0,"address":"\#(address)","value":"1200000","is_spent":false,"reference_script":\#(hash.map { #"{"hash":"\#($0)","type":"timelock","bytes":null,"value":\#(json)}"# } ?? "null")}"#
            case .yaci:
                #"{"tx_hash":"\#(tx)","output_index":0,"address":"\#(address)","amount":[{"unit":"lovelace","quantity":"1200000"}]\#(hash.map { #","reference_script_hash":"\#($0)""# } ?? "")}"#
            }
        }
        let array = "[" + rows.joined(separator: ",") + "]"
        return self == .iagon ? #"{"success":true,"data":\#(array),"pagination":{"hasMore":false}}"# : array
    }

    /// The reply of `route` about a native script.
    func reply(_ route: Route, _ carrier: ScriptCarrier, json: String) -> MockRoute {
        let fields = switch route {
        case .info: #""script_hash":"\#(carrier.hash)","type":"timelock","serialised_size":null"#
        case .transaction: #""cbor":"\#(carrier.cbor.toHex)""#
        case .scriptCBOR: #""cbor":"""#
        case .json: self == .iagon ? String(json.dropFirst().dropLast()) : #""json":\#(json)"#
        }
        switch self {
        case .iagon: return .json(#"{"success":true,"data":{\#(fields)}}"#)
        case .koios: return .json(#"[{\#(fields),"tx_hash":"\#(carrier.id)"}]"#)
        default: return .json("{\(fields)}")
        }
    }

    /// A context whose address holds a plain output and one for each of `scripts`.
    func context(
        _ scripts: [(tx: String, hash: String, json: String)],
        middlewares: [any ClientMiddleware] = [],
        _ answer: @escaping @Sendable (Route) throws -> MockRoute?
    ) async throws -> (any ChainContext, RequestLog) {
        let list = self.list
        let body = rows([(String(repeating: "39", count: 32), nil, "null")] + scripts.map { ($0.tx, $0.hash, $0.json) })
        let named = Dictionary(uniqueKeysWithValues: routes.map { ($1, $0) })
        let respond: @Sendable (String) throws -> MockRoute? = { operation in
            if operation == list { return .json(body) }
            return try named[operation].flatMap(answer)
        }
        switch self {
        case .blockfrost:
            let transport = Overlay(fallback: MockTransport(), respond: respond)
            return (try await BlockFrostChainContext(
                projectId: "fake", network: .preview,
                client: SwiftBlockfrostAPI.Client(serverURL: Overlay.url, transport: transport, middlewares: middlewares)), transport.log)
        case .iagon:
            let transport = Overlay(fallback: MockRouteTransport(routes: [:]), respond: respond)
            return (try await IagonInsightChainContext(
                apiKey: "iagi_fake", network: .mainnet, environmentVariable: nil,
                client: SwiftIagonInsightAPI.Client(serverURL: Overlay.url, transport: transport, middlewares: middlewares)), transport.log)
        case .koios:
            let transport = Overlay(fallback: KoiosMockTransport(), respond: respond)
            return (try await KoiosChainContext(
                network: .preview, client: SwiftKoios.Client(serverURL: Overlay.url, transport: transport, middlewares: middlewares)), transport.log)
        case .yaci:
            let transport = Overlay(fallback: MockYaciTransport(), respond: respond)
            return (try YaciDevkitChainContext(
                network: .custom(42),
                client: SwiftYaciAPI.Client(serverURL: Overlay.url, transport: transport, middlewares: middlewares),
                admin: MockYaciDevkitAdmin()), transport.log)
        }
    }
}

/// Answers what `respond` does, and everything else as `fallback`.
private struct Overlay: ClientTransport {
    static let url = URL(string: "http://localhost:8080")!

    let fallback: any ClientTransport
    let respond: @Sendable (String) throws -> MockRoute?
    let log = RequestLog()

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        log.append(SeenRequest(operationID: operationID, request: request, body: nil, baseURL: baseURL))
        guard let route = try respond(operationID) else {
            return try await fallback.send(request, body: body, baseURL: baseURL, operationID: operationID)
        }
        return try await MockRouteTransport(routes: [operationID: route])
            .send(request, body: nil, baseURL: baseURL, operationID: operationID)
    }
}

/// `all` clauses around one signature: `levels` arrays and objects deep, and its CBOR.
private func nested(_ levels: Int) -> (json: String, cbor: String) {
    let clauses = levels / 2
    return (
        String(repeating: #"{"type":"all","scripts":["#, count: clauses)
            + #"{"type":"sig","keyHash":"\#(ScriptCarrier.key)"}"# + String(repeating: "]}", count: clauses),
        String(repeating: "820181", count: clauses) + "8200581c" + ScriptCarrier.key
    )
}

@Suite("Reference scripts by route")
struct ReferenceScriptRoutesTests {
    private func carrier(_ backend: Backend, _ script: String = "8200581c" + ScriptCarrier.key) throws -> ScriptCarrier {
        try ScriptCarrier(script: script, at: backend.address)
    }

    private func utxos(_ context: any ChainContext, _ backend: Backend) async throws -> [UTxO] {
        try await context.utxos(address: try Address(from: .string(backend.address)))
    }

    // MARK: JSON

    @Test("An ordinary native script is read from its JSON when its transaction is not served, or does not decode",
          arguments: Backend.allCases, [MockRoute.empty(status: 404), nil])
    private func jsonFallback(_ backend: Backend, transaction: MockRoute?) async throws {
        let carrier = try carrier(backend), json = nested(0).json
        let undecodable = backend == .iagon ? #"{"success":true,"data":{"cbor":"84a0"}}"# : #"{"cbor":"84a0"}"#
        let (context, _) = try await backend.context([(carrier.id, carrier.hash, json)]) { route in
            route == .transaction || route == .scriptCBOR
                ? transaction ?? .json(undecodable) : backend.reply(route, carrier, json: json)
        }
        let script = try #require(try await utxos(context, backend).first { $0.input == carrier.input }?.output.script)
        #expect(try scriptHash(script: script).payload.toHex == carrier.hash)
    }

    @Test("A script whose JSON gives another hash is not taken from it", arguments: Backend.allCases)
    private func jsonOfAnotherHash(_ backend: Backend) async throws {
        let carrier = try carrier(backend, ScriptCarrier.unusual[0].script), json = ScriptCarrier.unusual[0].json
        let (context, _) = try await backend.context([(carrier.id, carrier.hash, json)]) { route in
            route == .transaction || route == .scriptCBOR
                ? .empty(status: 404) : backend.reply(route, carrier, json: json)
        }
        let error = await #expect(throws: IncompleteListError<UTxO>.self) { _ = try await utxos(context, backend) }
        #expect(error?.readable.count == 1)
        #expect(error?.unreadable.map(\.id) == ["\(carrier.id)#0"])
    }

    // The clients refuse ledger JSON of more than 128 levels.
    @Test("JSON of 100 levels is read, and of more than 128 leaves the other outputs or throws, without a crash",
          arguments: Backend.allCases, [100, 200, 1000, 5000])
    private func deepJSON(_ backend: Backend, levels: Int) async throws {
        let json = nested(levels).json
        let carrier = try carrier(backend, levels == 100 ? nested(levels).cbor : nested(0).cbor)
        let (context, _) = try await backend.context([(carrier.id, carrier.hash, json)]) { route in
            route == .transaction || route == .scriptCBOR
                ? .empty(status: 404) : backend.reply(route, carrier, json: json)
        }
        if levels == 100 {
            let found = try await utxos(context, backend).first { $0.input == carrier.input }?.output.script
            #expect(try found.map { try scriptHash(script: $0).payload.toHex } == carrier.hash)
        } else if backend == .koios {
            // The script is part of the list, which a client given to the context reads whole.
            await #expect(throws: CardanoChainError.self) { _ = try await utxos(context, backend) }
        } else {
            let error = await #expect(throws: IncompleteListError<UTxO>.self) { _ = try await utxos(context, backend) }
            #expect(error?.readable.count == 1)
        }
    }

    @Test("Koios: a native script its JSON does not give is read from its transaction",
          arguments: ScriptCarrier.unusual.indices)
    func koiosUnusual(_ index: Int) async throws {
        let unusual = ScriptCarrier.unusual[index]
        let carrier = try carrier(.koios, unusual.script)
        let (context, _) = try await Backend.koios.context(
            [(carrier.id, carrier.hash, unusual.json)], middlewares: [JSONDepthMiddleware()]
        ) {
            Backend.koios.reply($0, carrier, json: unusual.json)
        }
        let utxos = try await utxos(context, .koios)
        #expect(utxos.count == 2)
        let script = try #require(utxos.first { $0.input == carrier.input }?.output.script)
        #expect(try scriptHash(script: script).payload.toHex == carrier.hash)
    }

    @Test("With the depth limit, a script nested too deep leaves the other outputs in the error",
          arguments: Backend.allCases)
    private func limitedJSON(_ backend: Backend) async throws {
        for (levels, readable) in [(40, true), (200, false), (5000, false)] {
            let json = nested(levels).json
            let carrier = try carrier(backend, nested(min(levels, 200)).cbor)
            let (context, _) = try await backend.context(
                [(carrier.id, carrier.hash, json)], middlewares: [JSONDepthMiddleware()]
            ) { route in
                route == .transaction || route == .scriptCBOR
                    ? .empty(status: 404) : backend.reply(route, carrier, json: json)
            }
            if readable {
                #expect(try await utxos(context, backend).count == 2)
            } else {
                let error = await #expect(throws: IncompleteListError<UTxO>.self) { _ = try await utxos(context, backend) }
                #expect(error?.readable.count == 1 && error?.unreadable.map(\.id) == ["\(carrier.id)#0"])
            }
        }
    }

    // MARK: Koios Plutus scripts

    /// A context whose one script is a PlutusV3 script listed with `bytes` and `hash`.
    private func koiosPlutus(
        bytes: String, hash: String?, transaction: MockRoute
    ) async throws -> KoiosChainContext {
        let id = try plutusCarrier.id
        let row = #"""
            {"tx_hash":"\#(id)","tx_index":0,"address":"\#(testnetAddress)","value":"1200000",
             "is_spent":false,"reference_script":{"hash":\#(hash.map { "\"\($0)\"" } ?? "null"),"type":"plutusV3",
             "bytes":"\#(bytes)","value":null}}
            """#
        return try await KoiosChainContext(network: .preview, client: SwiftKoios.Client(
            serverURL: Overlay.url, transport: Overlay(fallback: KoiosMockTransport()) { operation in
                switch operation {
                case "address_utxos", "utxo_info": .json("[\(row)]")
                case "tx_cbor": transaction
                default: nil
                }
            }))
    }

    private static let plutus = "4746010000222499"
    /// A transaction whose output 0 holds the PlutusV3 script ``plutus``.
    private var plutusCarrier: (id: String, cbor: String, hash: String) {
        get throws {
            let address = try Address(from: .string(testnetAddress)).toBytes().toHex
            let body = "a30081825820" + String(repeating: "02", count: 32) + "000181a3005839" + address
                + "011a00124f8003d8184a8203" + Self.plutus + "0200"
            let cbor = "84" + body + "a0f5f6"
            let script = PlutusV3Script(data: Data(hex: "46010000222499"))
            return (try Transaction.fromCBOR(data: Data(hex: cbor)).transactionBody.id.payload.toHex, cbor,
                    try scriptHash(script: .plutusV3Script(script)).payload.toHex)
        }
    }

    @Test("Koios: a Plutus script is taken only under its own hash, else from its transaction")
    func koiosPlutusHash() async throws {
        let carrier = try plutusCarrier
        let address = try Address(from: .string(testnetAddress))
        let input = TransactionInput(transactionId: try TransactionId(from: .string(carrier.id)), index: 0)
        let served = MockRoute.json(#"[{"tx_hash":"\#(carrier.id)","cbor":"\#(carrier.cbor)"}]"#)
        let good = "46010000222499", bad = "46010000222498"

        // Right as listed, without a transaction; and wrong, with one.
        for (bytes, transaction) in [(good, MockRoute.empty(status: 404)), (bad, served)] {
            let context = try await koiosPlutus(bytes: bytes, hash: carrier.hash, transaction: transaction)
            for script in [try await context.utxos(address: address).first?.output.script,
                           try await context.utxo(input: input)?.0.output.script] {
                #expect(try script.map { try scriptHash(script: $0).payload.toHex } == carrier.hash)
            }
        }
        for (bytes, hash) in [(bad, carrier.hash), (good, nil)] as [(String, String?)] {
            let context = try await koiosPlutus(bytes: bytes, hash: hash, transaction: .empty(status: 404))
            let error = await #expect(throws: IncompleteListError<UTxO>.self) {
                _ = try await context.utxos(address: address)
            }
            #expect(error?.unreadable.map(\.id) == ["\(carrier.id)#0"])
            await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: input) }
        }
    }

    @Test("Koios: a 429 while scripts are read is waited out")
    func koiosRateLimit() async throws {
        let unusual = ScriptCarrier.unusual[0]
        let carrier = try carrier(.koios, unusual.script)
        let refusals = Box(2)
        let (context, log) = try await Backend.koios.context(
            [(carrier.id, carrier.hash, unusual.json)],
            middlewares: KoiosChainContext.middlewares(apiKey: nil).map {
                $0 is RateLimitMiddleware ? RateLimitMiddleware(delays: [.milliseconds(1), .milliseconds(1)]) : $0
            }
        ) { route in
            if refusals.value > 0 {
                refusals.value -= 1
                return .json("[]", status: 429)
            }
            return Backend.koios.reply(route, carrier, json: unusual.json)
        }
        #expect(try await utxos(context, .koios).count == 2)
        #expect(log.all.filter { $0.operationID == "tx_cbor" }.count == 3)
    }

    // MARK: Requests without an answer

    @Test("A request refused ends the read, and is not blamed on the scripts, whatever its body",
          arguments: Backend.allCases, [400, 402, 403, 429, 500, 503])
    private func refused(_ backend: Backend, status: Int) async throws {
        try await refused(backend, .json(
            #"{"success":false,"error":"no","status_code":\#(status),"message":"no"}"#, status: status))
        try await refused(backend, MockRoute(status: status, body: "<html>no</html>", contentType: "text/html"))
    }

    private func refused(_ backend: Backend, _ refusal: MockRoute) async throws {
        // Not what the transaction gives, so that Koios asks for it.
        let carrier = try carrier(backend, ScriptCarrier.unusual[0].script), json = ScriptCarrier.unusual[0].json
        let scripts = (0..<90).map { (String(format: "%064x", $0), String(format: "%056x", $0), json) }
        for failing in backend.routes.keys {
            let (context, log) = try await backend.context(scripts) { route in
                if route == failing { return refusal }
                return route == .transaction || route == .scriptCBOR
                    ? .empty(status: 404) : backend.reply(route, carrier, json: json)
            }
            let error = await #expect(throws: (any Error).self, "\(failing)") { _ = try await utxos(context, backend) }
            #expect(!(error is IncompleteListError<UTxO>), "\(failing)")
            let asked = log.all.filter { $0.operationID == backend.routes[failing] }.count
            #expect(asked >= 1 && asked <= 2 * ReferenceScripts.workers, "\(failing)")
        }
    }

    @Test("A connection that drops, or a call cancelled, is not blamed on the scripts", arguments: Backend.allCases)
    private func dropped(_ backend: Backend) async throws {
        let carrier = try carrier(backend, ScriptCarrier.unusual[0].script), json = ScriptCarrier.unusual[0].json
        for failure in [URLError(.networkConnectionLost), CancellationError()] as [any Error] {
            for failing in backend.routes.keys {
                let (context, _) = try await backend.context([(carrier.id, carrier.hash, json)]) { route in
                    if route == failing { throw failure }
                    return route == .transaction || route == .scriptCBOR
                        ? .empty(status: 404) : backend.reply(route, carrier, json: json)
                }
                let error = await #expect(throws: (any Error).self) { _ = try await utxos(context, backend) }
                #expect(!(error is IncompleteListError<UTxO>), "\(failing)")
                // Blockfrost and Koios say that their list failed; the others let the error through.
                if backend == .iagon || backend == .yaci {
                    #expect(error.map(ReferenceScripts.gotNoAnswer) == true, "\(failing)")
                }
            }
        }
    }

    @Test("Yaci: any call lets a dropped connection and a cancellation through, and names other failures")
    func yaciErrors() async throws {
        func error(_ transport: Overlay) async throws -> (any Error)? {
            let context = try YaciDevkitChainContext(
                network: .custom(42), client: SwiftYaciAPI.Client(serverURL: Overlay.url, transport: transport),
                admin: MockYaciDevkitAdmin())
            return await #expect(throws: (any Error).self) { _ = try await context.epoch() }
        }
        let dropped = try await error(Overlay(fallback: MockYaciTransport()) { _ in throw URLError(.timedOut) })
        #expect((dropped as? ClientError)?.underlyingError is URLError)
        let cancelled = try await error(Overlay(fallback: MockYaciTransport()) { _ in throw CancellationError() })
        #expect((cancelled as? ClientError)?.underlyingError is CancellationError)
        let refused = try await error(Overlay(fallback: MockYaciTransport()) { _ in .json("{}", status: 500) })
        #expect(refused is CardanoChainError)
    }

    // MARK: The clients this package makes

    @Test("A default client reads a reply around what is nested too deep")
    func defaultClient() async throws {
        let deep = nested(5000).json
        let yaci = try LoopbackFileServer(document: Data(#"{"extra":\#(deep),"epoch":12}"#.utf8), pause: 0)
        let context = try YaciDevkitChainContext(
            apiURL: "http://127.0.0.1:\(yaci.port)", network: .custom(42), admin: MockYaciDevkitAdmin())
        #expect(try await context.epoch() == 12)

        let (_, body) = try await MockTransport().send(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/epochs/latest"), body: nil,
            baseURL: Overlay.url, operationID: "get/epochs/latest")
        let epoch = try await String(collecting: #require(body), upTo: 1 << 20)
        let brace = try #require(epoch.firstIndex(of: "{"))
        let document = #"{"extra":\#(deep),"# + epoch[epoch.index(after: brace)...]
        let blockfrost = try LoopbackFileServer(document: Data(document.utf8), pause: 0)
        _ = try await BlockFrostChainContext(
            projectId: "fake", network: .preview, basePath: "http://127.0.0.1:\(blockfrost.port)")
        withExtendedLifetime((yaci, blockfrost)) {}
    }

    // MARK: Datums

    @Test("Iagon: an inline datum has the hash of the bytes it was written in", arguments: [
        "1801", "1b0000000000000001", "9f1800ff", "c24101", "d87980",
    ])
    func iagonDatum(_ datum: String) async throws {
        let count = String(format: "%02x", datum.count / 2 + 0x40)
        let address = try Address(from: .string(mainnetAddress))
        let output = "a300581d" + address.toBytes().toHex + "011a00124f80028201d818" + count + datum
        let cbor = Data(hex: "84a30081825820" + String(repeating: "02", count: 32) + "000181" + output + "0200a0f5f6")
        let input = TransactionInput(transactionId: try Transaction.fromCBOR(data: cbor).transactionBody.id, index: 0)
        let id = input.transactionId.payload.toHex
        typealias Ops = SwiftIagonInsightAPI.Operations

        func utxo(listed: String) async throws -> UTxO? {
            let transport = MockRouteTransport(routes: [
                Ops.GetTxsTxHashCbor.id: .json(#"{"success":true,"data":{"cbor":"\#(cbor.toHex)"}}"#),
                Ops.GetTxTxHash.id: .json(#"{"success":true,"data":{"hash":"\#(id)","slot_no":205123390}}"#),
                Ops.GetTxsTxHashUtxos.id: .json("""
                    {"success":true,"data":{"hash":"\(id)","outputs":[{"output_index":0,"address":"\(mainnetAddress)",
                     "value":{"lovelace":1200000},"datum_type":"inline","inline_datum":"\(listed)"}]}}
                    """),
                Ops.GetOutputsAddressAddress.id: .json("""
                    {"success":true,"data":[{"tx_hash":"\(id)","output_index":0,"address":"\(mainnetAddress)",
                     "value":{"lovelace":1200000},"spent_by":null}],"pagination":{"hasMore":false}}
                    """),
            ])
            let context = try await IagonInsightChainContext(
                apiKey: "iagi_fake", network: .mainnet, environmentVariable: nil,
                client: SwiftIagonInsightAPI.Client(serverURL: Overlay.url, transport: transport))
            return try await context.utxo(input: input)?.0
        }
        let found = try #require(try await utxo(listed: datum))
        #expect(try found.output.datumOption?.inlineDatumHash()?.payload.toHex
            == RawPlutusData.fromCBOR(data: Data(hex: datum)).hash().payload.toHex)
        // Another datum, and the same value written another way.
        for other in ["02", datum == "d87980" ? "d87a80" : "01"] {
            await #expect(throws: CardanoChainError.self) { _ = try await utxo(listed: other) }
        }
    }

    // MARK: DReps

    @Test("Iagon: a DRep that no stake distribution has yet has no voting power")
    func newDRep() async throws {
        let id = "drep1000002hneyj7jl9y95m0zxdsg6dp9n9y59lvlm7xjqp4qh2jx7h"
        func info(_ power: String) async throws -> DRepInfo {
            let transport = MockRouteTransport(routes: [
                SwiftIagonInsightAPI.Operations.GetGovernanceDrepsDrepId.id: .json("""
                    {"success":true,"data":{"drep_id":"\(id)","has_script":false,"active":true,"deposit":"500000000",
                     "hex":"7bdef7aaf3c925e97ca42d36f119b0469a12cca4a17ecfefc6900350",\(power)}}
                    """)])
            let context = try await IagonInsightChainContext(
                apiKey: "iagi_fake", network: .mainnet, environmentVariable: nil,
                client: SwiftIagonInsightAPI.Client(serverURL: Overlay.url, transport: transport))
            return try await context.drepInfo(drep: try DRep(from: id))
        }
        #expect(try await info(#""voting_power":null,"voting_power_epoch":null"#).stake == 0)
        #expect(try await info(#""voting_power":"7","voting_power_epoch":671"#).stake == 7)
        await #expect(throws: CardanoChainError.self) {
            _ = try await info(#""voting_power":null,"voting_power_epoch":671"#)
        }
    }
}

@Suite("Depth of JSON replies")
struct JSONDepthMiddlewareTests {
    private func pruned(_ json: String, limit: Int = 2) -> String? {
        JSONDepthMiddleware.pruned(Data(json.utf8), limit: limit).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test("Only what is too deep is replaced", arguments: [
        (#"{"a":[[1,{"b":2}],3],"c":{"d":1}}"#, #"{"a":[null,3],"c":{"d":1}}"#),
        (#"[[{"x":"]}"},[]],"[[["]"#, #"[[null,null],"[[["]"#),
        (#"[["\"[[",{"k\\":"\\"}]]"#, #"[["\"[[",null]]"#),
    ])
    func prunes(_ json: String, _ expected: String) {
        #expect(pruned(json) == expected)
    }

    @Test("A reply within the limit is left as it is", arguments: [
        "{}", #"{"a":[1,"[[[["]}"#, #"[["\"[["]]"#, "", "7",
    ])
    func keeps(_ json: String) {
        #expect(pruned(json) == nil)
    }
}

@Suite("Replies that are free-form JSON")
struct FreeFormJSONTests {
    private func send(_ operation: String, _ body: String, status: Int = 200) async throws -> String {
        let (response, reply) = try await JSONDepthMiddleware().intercept(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/x"), body: nil,
            baseURL: Overlay.url, operationID: operation
        ) { _, _, _ in
            (HTTPResponse(status: .init(code: status), headerFields: [.contentType: "application/json"]), HTTPBody(body))
        }
        #expect(response.status.code == status)
        return try await String(collecting: #require(reply), upTo: 1 << 20)
    }

    @Test("One that is too deep throws, where a list or a refusal is cut", arguments: JSONDepthMiddleware.freeForm)
    func refuses(_ operation: String) async throws {
        let deep = nested(100).json, shallow = nested(40).json
        await #expect(throws: CardanoChainError.self) { _ = try await send(operation, deep) }
        #expect(try await send(operation, shallow) == shallow)
        #expect(try await send(operation, deep, status: 500).contains("null"))
        #expect(try await send("address_utxos", deep).contains("null"))
    }

    @Test("Every operation named is one of a client")
    func names() {
        typealias Blockfrost = SwiftBlockfrostAPI.Operations
        typealias Koios = SwiftKoios.Operations
        typealias Iagon = SwiftIagonInsightAPI.Operations
        typealias Nexus = SwiftNexusAPI.Operations
        typealias Yaci = SwiftYaciAPI.Operations
        #expect(JSONDepthMiddleware.freeForm == [
            Blockfrost.GetScriptsScriptHashJson.id, Blockfrost.GetScriptsDatumDatumHash.id,
            Blockfrost.GetTxsHashMetadata.id, Blockfrost.GetMetadataTxsLabelsLabel.id,
            Koios.ScriptInfo.id, Koios.DatumInfo.id, Koios.TxMetadata.id, Koios.DrepMetadata.id,
            Iagon.GetScriptsScriptHashJson.id, Iagon.GetDatumDatumHash.id, Iagon.GetTxsTxHashMetadata.id,
            Iagon.GetMetadataTxsLabelsLabel.id, Iagon.GetPoolsPoolIdMetadata.id,
            Nexus.GetDatumByHash.id, Nexus.GetDatumsByHashes.id, Nexus.TxMetadata.id, Nexus.GetMetadataByLabel.id,
            Yaci.GetScriptJsonByHash.id, Yaci.GetScriptDetailsByHash.id, Yaci.GetDatumJsonByHash.id,
            Yaci.GetMetadataByTxHash.id, Yaci.GetMetadataByLabel.id,
        ])
    }
}
