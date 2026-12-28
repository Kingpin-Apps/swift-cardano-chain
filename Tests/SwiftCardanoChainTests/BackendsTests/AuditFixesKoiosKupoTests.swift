import BigInt
import Foundation
import SwiftCardanoCore
import SwiftKoios
import SwiftKupo
import Testing

@testable import SwiftCardanoChain

@Suite("Audit fixes: Kupo")
struct AuditFixesKupoTests {
    static func addressContext(match body: String) -> KupoChainContext {
        KupoTests.context(KupoMockTransport(routes: [
            "/matches/\(KupoTests.address)": .init(flags: ["unspent", "resolve_hashes"], body: "[\(body)]")
        ]))
    }

    @Test("An asset unit with no policy id throws instead of trapping", arguments: ["", "."])
    func assetUnitWithoutPolicy(unit: String) async throws {
        let body = KupoTests.match(index: 0, datumType: nil, datum: nil, scriptHash: nil, script: nil, spent: false)
            .replacingOccurrences(of: #""\#(KupoTests.policy)": 7"#, with: #""\#(unit)": 7"#)
        #expect(body.contains(#""\#(unit)": 7"#))
        let context = Self.addressContext(match: body)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(KupoTests.address)))
        }
    }

    // MARK: Datum and native script binding

    @Test("The fixture datum hashes to the hash it is served under")
    func fixtureDatumMatchesHash() throws {
        let bytes = try #require(Data(hexString: "d87980"))
        #expect(try KupoChainContext.checkedDatum(bytes, hash: KupoTests.datumHash) == bytes)
    }

    @Test("An inline datum that does not hash to its listed hash is refused")
    func mismatchedInlineDatum() async throws {
        let body = KupoTests.match(index: 0, datumType: "inline", datum: "d87a80", scriptHash: nil, script: nil, spent: false)
        let context = Self.addressContext(match: body)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(KupoTests.address)))
        }
    }

    @Test("A fetched inline datum that does not hash to its listed hash is refused")
    func mismatchedFetchedDatum() async throws {
        let transport = KupoMockTransport(routes: [
            "/matches/\(KupoTests.address)": .init(
                flags: ["unspent", "resolve_hashes"],
                body: "[" + KupoTests.match(
                    index: 0, datumType: "inline", datum: nil, scriptHash: nil, script: nil, spent: false) + "]"),
            "/datums/\(KupoTests.datumHash)": .init(body: #"{"datum": "d87a80"}"#),
        ])
        let context = KupoTests.context(transport)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(KupoTests.address)))
        }
        #expect(transport.paths.contains("/datums/\(KupoTests.datumHash)"))
    }

    @Test("datumCBOR(hash:) and datum(hash:) refuse bytes that do not hash to the requested hash")
    func mismatchedDatumByHash() async throws {
        let context = KupoTests.context(KupoMockTransport(routes: [
            "/datums/\(KupoTests.datumHash)": .init(body: #"{"datum": "d87a80"}"#)
        ]))
        let hash = try DatumHash(payload: Data(hex: KupoTests.datumHash))
        await #expect(throws: CardanoChainError.self) { _ = try await context.datumCBOR(hash: hash) }
        await #expect(throws: CardanoChainError.self) { _ = try await context.datum(hash: hash) }
    }

    @Test("A native script that does not hash to its listed hash is refused")
    func mismatchedNativeScript() async throws {
        let script = Components.Schemas.Script(language: .native, script: KupoTests.nativeHex)
        #expect(throws: CardanoChainError.self) {
            _ = try KupoChainContext.scriptType(script, hash: String(repeating: "00", count: 28))
        }
        _ = try KupoChainContext.scriptType(script, hash: try KupoTests.nativeHash())

        let body = KupoTests.match(
            index: 0, datumType: nil, datum: nil, scriptHash: String(repeating: "00", count: 28),
            script: #"{"language": "native", "script": "\#(KupoTests.nativeHex)"}"#, spent: false)
        let context = Self.addressContext(match: body)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(KupoTests.address)))
        }
    }

    // MARK: utxo(input:) bound to the request

    @Test("A Kupo match for another output is ignored, and the wrapped context is asked")
    func mismatchedKupoReference() async throws {
        let transport = KupoMockTransport(routes: [
            "/matches/3@\(KupoTests.txId)": .init(
                flags: ["resolve_hashes"],
                body: "[" + KupoTests.match(index: 4, datumType: nil, datum: nil, scriptHash: nil, script: nil, spent: true) + "]")
        ])
        let input = try KupoTests.input(3)
        #expect(try await KupoTests.context(transport).utxo(input: input) == nil)

        let wrapped = AuditWrappedUTxOContext()
        let (utxo, isSpent) = try #require(try await KupoTests.context(transport, wrapping: wrapped).utxo(input: input))
        #expect(utxo.input == input)
        #expect(!isSpent)
        #expect(await wrapped.asked == [input])
    }
}

/// Answers `utxo(input:)` with a plain output for whatever input it is asked about.
actor AuditWrappedUTxOContext: ChainContext {
    nonisolated let name = "Wrapped"
    nonisolated let type: ContextType = .online
    nonisolated let networkId: NetworkId = .testnet
    var asked: [TransactionInput] = []

    func protocolParameters() async throws -> ProtocolParameters { throw CardanoChainError.notImplemented(nil) }
    func genesisParameters() async throws -> GenesisParameters { throw CardanoChainError.notImplemented(nil) }
    func epoch() async throws -> Int { 0 }
    func era() async throws -> Era? { nil }
    func lastBlockSlot() async throws -> Int { 0 }

    func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        asked.append(input)
        let output = TransactionOutput(address: try Address(from: .string(KupoTests.address)), amount: Value(coin: 1_000_000))
        return (UTxO(input: input, output: output), false)
    }
}

@Suite("Audit fixes: Koios")
struct AuditFixesKoiosTests {
    static let txHash = "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58"

    static func context(_ overrides: [String: String] = [:]) async throws -> KoiosChainContext {
        try await KoiosChainContext(
            network: .preview,
            client: SwiftKoios.Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport(overrides: overrides)
            )
        )
    }

    static func utxoRow(index: Int, value: String = "1000000", quantity: String = "50") -> String {
        """
        {"tx_hash": "\(txHash)", "tx_index": \(index),
         "address": "\(KupoTests.address)", "value": "\(value)",
         "datum_hash": null, "inline_datum": null, "reference_script": null,
         "asset_list": [{"policy_id": "b0d07d45fe9514f80213f4020e5a61241458be626841cde717cb38a7",
                         "asset_name": "6574636f696e", "quantity": "\(quantity)"}],
         "is_spent": false}
        """
    }

    @Test("utxo(input:) returns only the row for the requested output")
    func utxoBoundToRequest() async throws {
        let id = try TransactionId(from: .string(Self.txHash))
        // The canned response is for output 0; asking for output 1 finds nothing.
        #expect(try await Self.context().utxo(input: TransactionInput(transactionId: id, index: 1)) == nil)

        let context = try await Self.context(["utxo_info": "[\(Self.utxoRow(index: 5)),\(Self.utxoRow(index: 1))]"])
        let (utxo, _) = try #require(try await context.utxo(input: TransactionInput(transactionId: id, index: 1)))
        #expect(utxo.input == TransactionInput(transactionId: id, index: 1))
    }

    // MARK: Operational certificate counter

    @Test("An op-cert counter of Int.max throws instead of overflowing")
    func opCertCounterOverflow() async throws {
        let poolInfo = """
            [{"pool_id_bech32": "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy",
              "pool_id_hex": "0f292fcaa02b8b2f9b3c8f9fd8e0bb21abedb692a6d5058df3ef2735",
              "pool_status": "registered", "op_cert_counter": \(Int.max)}]
            """
        let context = try await Self.context(["pool_info": poolInfo])
        let pool = try PoolOperator(from: "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy")
        do {
            _ = try await context.kesPeriodInfo(pool: pool, opCert: nil)
            Issue.record("expected an out-of-range counter error")
        } catch CardanoChainError.valueError(let message) {
            #expect(message?.contains("no successor") == true)
        }
    }

    // MARK: Submitted transaction id

    static let fixtureTxId = "f5cd70603aedb09e99c454f56f7afa59ad67c1def54d9022b70b8550a7b60700"

    static func fixtureTx() throws -> Data {
        let url = try #require(
            Bundle.module.url(forResource: fixtureTxId, withExtension: "hex", subdirectory: "data/tx"))
        let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return try #require(Data(hexString: hex))
    }

    @Test("A submit whose echoed id is not the submitted transaction's is refused")
    func submitEchoMismatch() async throws {
        let cbor = try Self.fixtureTx()
        #expect(try Transaction.fromCBOR(data: cbor).id?.payload.toHex == Self.fixtureTxId)
        // The mock always echoes 1bf8beed…, which is not this transaction's id.
        do {
            _ = try await Self.context().submitTxCBOR(cbor: cbor)
            Issue.record("expected a mismatched-id error")
        } catch CardanoChainError.transactionFailed(let message) {
            #expect(message?.contains(Self.fixtureTxId) == true)
        }
    }

    @Test("Submitting bytes that are not a transaction is refused")
    func submitNonTransaction() async throws {
        let context = try await Self.context()
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.submitTxCBOR(cbor: Data([0xde, 0xad, 0xbe, 0xef]))
        }
    }

    // MARK: Evaluation fails closed

    static let failedEvaluations: [String] = [
        // A JSON-RPC error.
        #"{"jsonrpc": "2.0", "method": "evaluateTransaction", "error": {"code": 3010, "message": "Some scripts failed"}}"#,
        // No result at all.
        #"{"jsonrpc": "2.0", "method": "evaluateTransaction"}"#,
        // A result that is not a list.
        #"{"jsonrpc": "2.0", "method": "evaluateTransaction", "result": {"EvaluationFailure": {}}}"#,
        // An entry with no budget.
        #"{"jsonrpc": "2.0", "result": [{"validator": {"purpose": "spend", "index": 0}}]}"#,
        // A negative budget.
        #"{"jsonrpc": "2.0", "result": [{"validator": {"purpose": "spend", "index": 0}, "budget": {"memory": -1, "cpu": 5}}]}"#,
    ]

    @Test("A failed or unreadable evaluation throws instead of returning no budgets", arguments: failedEvaluations)
    func evaluationFailsClosed(body: String) async throws {
        let context = try await Self.context(["ogmios": body])
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["spend:0"]))
        }
    }

    @Test("A readable evaluation still returns its budgets")
    func evaluationSucceeds() async throws {
        let units = try await Self.context().evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["spend:0"]))
        #expect(units.count == 1)
        #expect(units.values.first == ExecutionUnits(mem: 1_000_000, steps: 500_000_000))
    }

    @Test("An evaluation without a budget for every redeemer throws")
    func partialEvaluation() async throws {
        for keys in [["spend:0", "mint:0"], ["mint:0"]] {
            let context = try await Self.context()
            await #expect(throws: CardanoChainError.self) {
                _ = try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: keys))
            }
        }
    }

    // MARK: Output token quantities

    @Test("An output token quantity that is negative or above UInt64.max is refused",
          arguments: ["-1", "18446744073709551616"])
    func outOfRangeQuantity(quantity: String) async throws {
        let row = Self.utxoRow(index: 0, quantity: quantity)
        let byAddress = try await Self.context(["address_utxos": "[\(row)]"])
        await #expect(throws: CardanoChainError.self) {
            _ = try await byAddress.utxos(address: try Address(from: .string(KupoTests.address)))
        }
        let byInput = try await Self.context(["utxo_info": "[\(row)]"])
        let input = TransactionInput(transactionId: try TransactionId(from: .string(Self.txHash)), index: 0)
        await #expect(throws: CardanoChainError.self) { _ = try await byInput.utxo(input: input) }
    }

    @Test("An output token quantity of UInt64.max survives exactly")
    func maxQuantity() async throws {
        let context = try await Self.context(["utxo_info": "[\(Self.utxoRow(index: 0, quantity: "18446744073709551615"))]"])
        let input = TransactionInput(transactionId: try TransactionId(from: .string(Self.txHash)), index: 0)
        let (utxo, _) = try #require(try await context.utxo(input: input))
        let assets = try #require(utxo.output.amount.multiAsset.data.values.first)
        #expect(assets.data.values.first == BigInt(UInt64.max))
    }

    // MARK: Era

    @Test("The era comes from the protocol version, not the mainnet epoch table")
    func eraFromProtocolVersion() async throws {
        // The mock is at epoch 500 with protocol version 10.0; mainnet's epoch
        // table would give the same answer here, so also try Babbage's version.
        #expect(try await Self.context().era() == .conway)

        let params = KoiosMockResponses.protocolParams
            .replacingOccurrences(of: #""protocolVersion":{"major":10,"minor":0}"#, with: #""protocolVersion":{"major":8,"minor":0}"#)
        #expect(params != KoiosMockResponses.protocolParams)
        #expect(try await Self.context(["cli_protocol_params": params]).era() == .babbage)
    }
}

