import Foundation
import HTTPTypes
import OpenAPIRuntime
import SwiftBlockfrostAPI
import SwiftCardanoCore
import SwiftIagonInsightAPI
import SwiftKoios
import SwiftKupo
import SwiftNexusAPI
import SwiftOgmios
import SwiftYaciAPI
import Testing

@testable import SwiftCardanoChain

private let address =
    "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"
private let txHash = "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58"

/// Answers what `respond` does, and everything else as `fallback`.
private struct Overlay: ClientTransport {
    static let url = URL(string: "http://localhost:8080")!
    let fallback: any ClientTransport
    let respond: @Sendable (String) -> MockRoute?

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard let route = respond(operationID) else {
            return try await fallback.send(request, body: body, baseURL: baseURL, operationID: operationID)
        }
        return try await MockRouteTransport(routes: [operationID: route])
            .send(request, body: nil, baseURL: baseURL, operationID: operationID)
    }
}

/// A backend that gives an output's inline datum as bytes, and maybe their hash.
enum DatumBackend: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case blockfrost, iagon, koios, kupo, nexus, ogmios, yaci

    var testDescription: String { rawValue }

    /// The routes that read a datum the backend lists. Iagon's `utxo(input:)` and Nexus's
    /// `utxos(address:)` read it from the transaction or output instead.
    var routes: [Bool] {
        switch self {
        case .iagon: [true]
        case .nexus: [false]
        default: [true, false]
        }
    }

    /// The output this backend returns for a row with `datum` listed under `hash`.
    func output(datum: String, hash: String?, byAddress: Bool) async throws -> SwiftCardanoCore.TransactionOutput? {
        let context = try await context(datum: datum, hash: hash.map { "\"\($0)\"" } ?? "null")
        if byAddress {
            return try await context.utxos(address: try Address(from: .string(address))).first?.output
        }
        let input = TransactionInput(transactionId: try TransactionId(from: .string(txHash)), index: 0)
        return try await context.utxo(input: input)?.0.output
    }

    private func context(datum: String, hash: String) async throws -> any ChainContext {
        switch self {
        case .blockfrost:
            let row = """
                {"address":"\(address)","tx_hash":"\(txHash)","tx_index":0,"output_index":0,"block":"b",
                 "amount":[{"unit":"lovelace","quantity":"1200000"}],"data_hash":\(hash),"inline_datum":"\(datum)",
                 "collateral":false,"reference_script_hash":null,"consumed_by_tx":null}
                """
            return try await BlockFrostChainContext(projectId: "fake", network: .preview, client: SwiftBlockfrostAPI.Client(
                serverURL: Overlay.url, transport: Overlay(fallback: MockTransport()) { operation in
                    switch operation {
                    case "get/addresses/{address}/utxos": .json("[\(row)]")
                    case "get/txs/{hash}/utxos": .json(#"{"hash":"\#(txHash)","inputs":[],"outputs":[\#(row)]}"#)
                    default: nil
                    }
                }))
        case .iagon:
            let row = """
                {"transaction_id":"\(txHash)","output_index":0,"address":"\(address)","value":{"lovelace":1200000},
                 "datum_type":"inline","datum_hash":\(hash),"inline_datum":"\(datum)"}
                """
            return try await IagonInsightChainContext(
                apiKey: "iagi_fake", network: .preprod, environmentVariable: nil,
                client: SwiftIagonInsightAPI.Client(serverURL: Overlay.url, transport: MockRouteTransport(routes: [
                    SwiftIagonInsightAPI.Operations.GetUtxosAddressAddress.id:
                        .json(#"{"success":true,"data":[\#(row)],"pagination":{"hasMore":false}}"#)
                ])))
        case .koios:
            let row = """
                {"tx_hash":"\(txHash)","tx_index":0,"address":"\(address)","value":"1200000","is_spent":false,
                 "datum_hash":\(hash),"inline_datum":{"bytes":"\(datum)","value":{"int":1}},"reference_script":null}
                """
            return try await KoiosChainContext(network: .preview, client: SwiftKoios.Client(
                serverURL: Overlay.url, transport: Overlay(fallback: KoiosMockTransport()) { operation in
                    ["address_utxos", "utxo_info"].contains(operation) ? .json("[\(row)]") : nil
                }))
        case .kupo:
            let match = """
                [{"transaction_index":3,"transaction_id":"\(txHash)","output_index":0,"address":"\(address)",
                  "value":{"coins":2000000,"assets":{}},"datum_hash":\(hash),"datum_type":"inline","datum":"\(datum)",
                  "script_hash":null,"script":null,
                  "created_at":{"slot_no":100,"header_hash":"\(String(repeating: "01", count: 32))"},"spent_at":null}]
                """
            return KupoTests.context(KupoMockTransport(routes: [
                "/matches/\(address)": .init(flags: ["unspent", "resolve_hashes"], body: match),
                "/matches/0@\(txHash)": .init(flags: ["resolve_hashes"], body: match),
            ]))
        case .nexus:
            let row = """
                [{"tx_hash":"\(txHash)","output_index":0,"owner_addr":"\(address)",
                  "amounts":[{"unit":"lovelace","quantity":"2000000"}],"spent":false,
                  "inline_datum":"\(datum)","data_hash":\(hash)}]
                """
            return try await NexusChainContext(
                apiKey: "nxs_fake", network: .preprod, environmentVariable: nil,
                client: SwiftNexusAPI.Client(serverURL: Overlay.url, transport: MockRouteTransport(routes: [
                    SwiftNexusAPI.Operations.GetUtxos.id: .json(row)
                ])))
        case .ogmios:
            let listed = hash == "null" ? "" : #","datumHash":\#(hash)"#
            let entry = """
                {"transaction":{"id":"\(txHash)"},"index":0,"address":"\(address)",
                 "value":{"ada":{"lovelace":5000000}},"datum":"\(datum)"\(listed)}
                """
            let reply = #"{"jsonrpc":"2.0","method":"queryLedgerState/utxo","result":[\#(entry)],"id":null}"#
            return try await OgmiosChainContext(network: .preview, client: OgmiosClient(
                host: "localhost", port: 1337, httpOnly: true,
                httpConnection: MockOgmiosHTTPConnection(overrides: ["queryLedgerState/utxo": Data(reply.utf8)])))
        case .yaci:
            let fields = #""tx_hash":"\#(txHash)","output_index":0,"data_hash":\#(hash),"inline_datum":"\#(datum)""#
            return try YaciDevkitChainContext(network: .custom(42), client: SwiftYaciAPI.Client(
                serverURL: Overlay.url, transport: Overlay(fallback: MockYaciTransport()) { operation in
                    switch operation {
                    case "getUtxos_1":
                        .json(#"[{\#(fields),"address":"\#(address)","amount":[{"unit":"lovelace","quantity":"1200000"}]}]"#)
                    case "getUtxo":
                        .json(#"{\#(fields),"owner_addr":"\#(address)","lovelace_amount":1200000,"amounts":[{"unit":"lovelace","quantity":1200000}]}"#)
                    default: nil
                    }
                }), admin: MockYaciDevkitAdmin())
        }
    }
}

@Suite("Inline datums keep the bytes they were written in")
struct InlineDatumBytesTests {
    /// Datums that are written another way when they are encoded again, and one that is not.
    static let datums = [
        "1801",  // 1 in two bytes
        "1b0000000000000001",  // 1 in nine
        "d87998021801182a",  // Constr 0 [1, 42], the list's length and the 1 in two bytes
        "9f1800ff",  // an indefinite list
        "c24101",  // 1 as a bignum
        "a201021801" + "03",  // a map with the key 1 twice, written two ways
        "5f42abcd41efff",  // bytes in chunks
        "9901001801" + String(repeating: "00", count: 255),  // over 255 bytes, the first item 1 in two
        "d87980",
    ]

    private func hash(_ datum: String) throws -> String {
        try RawPlutusData.fromCBOR(data: Data(hex: datum)).hash().payload.toHex
    }

    @Test("The hash of a listed datum is that of its bytes", arguments: DatumBackend.allCases, datums)
    func keepsBytes(_ backend: DatumBackend, _ datum: String) async throws {
        let hash = try hash(datum)
        for byAddress in backend.routes {
            // Kupo lists every datum under its hash.
            for listed in backend == .kupo ? [hash] : [hash, nil] {
                let output = try #require(try await backend.output(datum: datum, hash: listed, byAddress: byAddress))
                let option = try #require(output.datumOption)
                #expect(try option.inlineDatumHash()?.payload.toHex == hash)
                #expect(option.datumCBOR?.toHex == datum)
                #expect(output.datumHash == nil)
                // And the output holds the same bytes when it is written and read again.
                let again = try SwiftCardanoCore.TransactionOutput.fromCBOR(data: output.toCBORData())
                #expect(try again.datumOption?.inlineDatumHash()?.payload.toHex == hash)
            }
        }
    }

    @Test("A datum listed under the hash of another is refused", arguments: DatumBackend.allCases)
    func refusesOtherHash(_ backend: DatumBackend) async throws {
        for byAddress in backend.routes {
            // The same value, written another way: only its bytes tell them apart.
            await #expect(throws: (any Error).self) {
                _ = try await backend.output(datum: "01", hash: hash("1801"), byAddress: byAddress)
            }
            _ = try await backend.output(datum: "01", hash: hash("01").uppercased(), byAddress: byAddress)
        }
    }

    @Test("Nexus: an output listed whole keeps its datum's bytes", arguments: datums)
    func nexusByAddress(_ datum: String) async throws {
        let owner = try Address(from: .string(address))
        let option = try LedgerValues.inlineDatum(Data(hex: datum), "test").toCBORData().toHex
        let pair = "82825820" + txHash + "00" + "a3005839" + owner.toBytes().toHex + "011a00124f8002" + option
        let context = try await NexusChainContext(
            apiKey: "nxs_fake", network: .preprod, environmentVariable: nil,
            client: SwiftNexusAPI.Client(serverURL: Overlay.url, transport: MockRouteTransport(routes: [
                SwiftNexusAPI.Operations.GetUtxosByAddress.id:
                    .json(#"[{"txHash":"\#(txHash)","txIndex":0,"cborHex":"\#(pair)","spent":false}]"#)
            ])))
        let output = try #require(try await context.utxos(address: owner).first?.output)
        #expect(try output.datumOption?.inlineDatumHash()?.payload.toHex == hash(datum))
    }

    #if CLIBACKENDS
    @Test("cardano-cli: inlineDatumRaw keeps its bytes", arguments: datums)
    func cardanoCLI(_ datum: String) throws {
        let option = try CardanoCliChainContext.datumOption(["inlineDatumRaw": .string(datum)], "test")
        #expect(try option?.inlineDatumHash()?.payload.toHex == hash(datum))
        #expect(option?.datumCBOR?.toHex == datum)
    }
    #endif

    @Test("Bytes that are not one Plutus datum are refused", arguments: ["", "0101", "6161", "ff", "82"])
    func notADatum(_ bytes: String) {
        #expect(throws: CardanoChainError.self) { try LedgerValues.inlineDatum(Data(hex: bytes), "test") }
    }

    @Test("The datum option is written with the shortest length", arguments: [
        (1, "41"), (23, "57"), (24, "5818"), (255, "58ff"), (256, "590100"), (65535, "59ffff"), (65536, "5a00010000"),
    ])
    func shortestLength(_ size: Int, _ head: String) throws {
        // A list of 0 to 3 bytes of header, then zeros.
        let items = size == 1 ? 0 : size <= 24 ? size - 1 : size <= 257 ? size - 2 : size - 3
        let start = size == 1 ? "00" : size <= 24 ? String(format: "%02x", 0x80 + items)
            : size <= 257 ? String(format: "98%02x", items) : String(format: "99%04x", items)
        let datum = Data(hex: start) + Data(repeating: 0, count: items)
        #expect(datum.count == size)
        let option = try LedgerValues.inlineDatum(datum, "test")
        #expect(try option.toCBORData() == Data(hex: "8201d818" + head) + datum)
    }
}
