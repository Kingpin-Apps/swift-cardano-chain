import Foundation
import SwiftCardanoCore
import SwiftOgmios
import Testing

@testable import SwiftCardanoChain

// MARK: - Fixtures

/// An Ogmios connection that answers through `respond` and records every
/// request, falling back to ``MockOgmiosHTTPConnection`` when `respond`
/// returns `nil`.
final class RecordingOgmiosHTTPConnection: HTTPConnectable, @unchecked Sendable {
    typealias Responder = @Sendable (_ method: String, _ params: [String: Any]?) -> Data?

    private let respond: Responder
    private let fallback: MockOgmiosHTTPConnection
    private let lock = NSLock()
    private var _requests: [(method: String, params: [String: Any]?)] = []

    init(overrides: [String: Data] = [:], respond: @escaping Responder = { _, _ in nil }) {
        self.respond = respond
        self.fallback = MockOgmiosHTTPConnection(overrides: overrides)
    }

    /// The params of every request for `method`, in order.
    func params(of method: String) -> [[String: Any]?] {
        lock.withLock { _requests.filter { $0.method == method }.map(\.params) }
    }

    func sendRequest(json: String) async throws -> Data {
        guard let request = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
            let method = request["method"] as? String
        else {
            return Data()
        }
        let params = request["params"] as? [String: Any]
        lock.withLock { _requests.append((method, params)) }
        if let data = respond(method, params) { return data }
        return try await fallback.sendRequest(json: json)
    }

    func get(url: URL) async throws -> Data {
        try await fallback.get(url: url)
    }
}

private func makeContext(
    _ connection: RecordingOgmiosHTTPConnection, network: SwiftCardanoCore.Network = .preview
) async throws -> OgmiosChainContext {
    let client = try await OgmiosClient(
        host: "localhost", port: 1337, httpOnly: true, httpConnection: connection)
    return try await OgmiosChainContext(network: network, client: client)
}

private func rpc(_ method: String, result: String) -> Data {
    Data(#"{"jsonrpc":"2.0","method":"\#(method)","result":\#(result),"id":null}"#.utf8)
}

private let fixtureAddress =
    "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"

/// One Ogmios UTxO entry at the fixture address, with `extra` JSON members.
private func utxoEntry(txId: String = String(repeating: "39", count: 32), index: Int = 0, extra: String = "")
    -> String
{
    let tail = extra.isEmpty ? "" : ", " + extra
    return #"{"transaction":{"id":"\#(txId)"},"index":\#(index),"address":"\#(fixtureAddress)","value":{"ada":{"lovelace":5000000}}\#(tail)}"#
}

private func utxoContext(_ entries: [String]) async throws -> OgmiosChainContext {
    let body = rpc("queryLedgerState/utxo", result: "[" + entries.joined(separator: ",") + "]")
    return try await makeContext(RecordingOgmiosHTTPConnection(overrides: ["queryLedgerState/utxo": body]))
}

// MARK: - Tests

@Suite("Ogmios audit fixes")
struct AuditFixesOgmiosTests {

    // MARK: Inline datums

    static let inlineDatums: [String] = [
        "d8799f01ff",  // Constr 0 [1]
        "182a",  // 42
        "825820" + String(repeating: "ab", count: 32) + "00",  // [bytes32, 0]
        "8200" + "5820" + String(repeating: "cd", count: 32),  // [0, bytes32]: reads as a datum option, wrongly
    ]

    @Test("An Ogmios inline datum is read as Plutus data", arguments: inlineDatums)
    func inlineDatumIsPlutusData(_ datumHex: String) async throws {
        let context = try await utxoContext([utxoEntry(extra: #""datum":"\#(datumHex)""#)])
        let utxos = try await context.utxos(address: try Address(from: .string(fixtureAddress)))
        let option = try #require(utxos.first?.output.datumOption)
        let expected = DatumOption(datum: try PlutusData.fromCBOR(data: Data(hex: datumHex)))
        #expect(option.type == 1)
        #expect(option == expected)
        #expect(utxos.first?.output.datumHash == nil)
    }

    // MARK: Native reference scripts

    /// `[0, keyHash]`: a ScriptPubkey native script.
    static let nativeScriptCBOR = "8200581c" + String(repeating: "ab", count: 28)

    @Test("An Ogmios native reference script is decoded from its cbor")
    func nativeScriptFromCBOR() async throws {
        let script = #""script":{"language":"native","json":"{}","cbor":"\#(Self.nativeScriptCBOR)"}"#
        let context = try await utxoContext([utxoEntry(extra: script)])
        let utxos = try await context.utxos(address: try Address(from: .string(fixtureAddress)))
        let decoded = try #require(utxos.first?.output.script)
        let expected = try NativeScript.fromCBOR(data: Data(hex: Self.nativeScriptCBOR))
        guard case .nativeScript(let native) = decoded else {
            Issue.record("Expected a native script, got \(decoded)")
            return
        }
        #expect(native == expected)
    }

    @Test("An Ogmios native reference script without cbor throws a clear error")
    func nativeScriptWithoutCBORThrows() async throws {
        let script = #""script":{"language":"native","json":"{\"clause\":\"signature\"}"}"#
        let context = try await utxoContext([utxoEntry(extra: script)])
        await #expect(throws: IncompleteListError<UTxO>.self) {
            _ = try await context.utxos(address: try Address(from: .string(fixtureAddress)))
        }
    }

    private static func object(_ clause: String, cbor: String? = nil) -> String {
        #""script":{"language":"native","json":\#(clause)\#(cbor.map { #","cbor":"\#($0)""# } ?? "")}"#
    }

    private static let key = String(repeating: "ab", count: 28)

    /// Every clause of Ogmios's published schema, and the same script in CBOR.
    static let clauses: [(json: String, cbor: String)] = [
        (#"{"clause":"signature","from":"\#(key)"}"#, "8200581c" + key),
        (#"{"clause":"any","from":[{"clause":"signature","from":"\#(key)"},{"clause":"before","slot":9}]}"#,
         "8202828200581c" + key + "820509"),
        (#"{"clause":"all","from":[{"clause":"after","slot":42}]}"#, "8201818204182a"),
        (#"{"clause":"some","atLeast":1,"from":[{"clause":"after","slot":42}]}"#, "830301818204182a"),
    ]

    @Test("A native script in the form of Ogmios's schema is read, with its cbor and without",
          arguments: clauses.indices, [true, false])
    func schemaNativeScript(_ index: Int, withCBOR: Bool) async throws {
        let (json, cbor) = Self.clauses[index]
        let hash = try scriptHash(script: .nativeScript(NativeScript.fromCBOR(data: Data(hex: cbor))))
        let context = try await utxoContext([
            utxoEntry(index: 1), utxoEntry(extra: Self.object(json, cbor: withCBOR ? cbor : nil)),
        ])
        let utxos = try await context.utxos(address: try Address(from: .string(fixtureAddress)))
        #expect(utxos.count == 2)
        let script = try #require(utxos.last?.output.script)
        #expect(try scriptHash(script: script) == hash)
        let single = try await utxoContext([utxoEntry(extra: Self.object(json, cbor: withCBOR ? cbor : nil))])
        let input = TransactionInput(
            transactionId: try TransactionId(from: .string(String(repeating: "39", count: 32))), index: 0)
        let found = try #require(try await single.utxo(input: input)?.0.output.script)
        #expect(try scriptHash(script: found) == hash)
    }

    /// Clauses that cannot be rebuilt: unknown, unfinished, or nested past any safe depth.
    static let unreadableClauses = [
        #"{"clause":"never"}"#, #"{"clause":"signature"}"#,
        String(repeating: #"{"clause":"all","from":["#, count: 5_000) + #"{"clause":"after","slot":1}"#
            + String(repeating: "]}", count: 5_000),
    ]

    @Test("One native script that cannot be rebuilt leaves the other outputs in the error",
          arguments: unreadableClauses.indices)
    func unreadableNativeScript(_ index: Int) async throws {
        let entry = utxoEntry(extra: Self.object(Self.unreadableClauses[index]))
        let context = try await utxoContext([utxoEntry(index: 1), entry])
        let error = await #expect(throws: IncompleteListError<UTxO>.self) {
            _ = try await context.utxos(address: try Address(from: .string(fixtureAddress)))
        }
        #expect(error?.readable.map(\.input.index) == [1])
        #expect(error?.unreadable.map(\.id) == [String(repeating: "39", count: 32) + "#0"])
        let input = TransactionInput(
            transactionId: try TransactionId(from: .string(String(repeating: "39", count: 32))), index: 0)
        let single = try await utxoContext([entry])
        await #expect(throws: CardanoChainError.self) { _ = try await single.utxo(input: input) }
    }

    // MARK: Evaluation

    @Test("An evaluation without a budget for every redeemer throws")
    func partialEvaluation() async throws {
        let result = #"[{"validator":{"purpose":"mint","index":0},"budget":{"memory":1,"cpu":2}}]"#
        for (keys, complete) in [(["mint:0"], true), (["mint:0", "mint:1"], false)] {
            let context = try await makeContext(RecordingOgmiosHTTPConnection(
                overrides: ["evaluateTransaction": rpc("evaluateTransaction", result: result)]))
            let cbor = transactionCBOR(redeemers: keys)
            if complete {
                #expect(try await context.evaluateTxCBOR(cbor: cbor)["mint:0"] == ExecutionUnits(mem: 1, steps: 2))
            } else {
                await #expect(throws: CardanoChainError.self) { _ = try await context.evaluateTxCBOR(cbor: cbor) }
            }
        }
    }

    // MARK: Reward account summaries

    /// The stake key hash of ``fixtureAddress``.
    static let fixtureStakeKeyHash = "f953ef67438a9b42d2b6e5ecf7594fdafc9a27e59252a0b10dc5ca0c"

    /// A reward account summary for `credential`, with `extra` JSON members.
    static func rewardSummary(
        credential: String = fixtureStakeKeyHash, from: String = "verificationKey",
        lovelace: String = "91570554888", extra: String = ""
    ) -> String {
        let tail = extra.isEmpty ? "" : ", " + extra
        return #"{"from":"\#(from)","credential":"\#(credential)","rewards":{"ada":{"lovelace":\#(lovelace)}},"deposit":{"ada":{"lovelace":2000000}}\#(tail)}"#
    }

    static func rewardSummariesContext(_ summaries: [String]) async throws -> OgmiosChainContext {
        let body = rpc("queryLedgerState/rewardAccountSummaries", result: "[" + summaries.joined(separator: ",") + "]")
        return try await makeContext(
            RecordingOgmiosHTTPConnection(overrides: ["queryLedgerState/rewardAccountSummaries": body]))
    }

    @Test("An Ogmios reward balance above Int64.max throws instead of trapping")
    func rewardBalanceAboveInt64Throws() async throws {
        let context = try await Self.rewardSummariesContext([Self.rewardSummary(lovelace: "9223372036854775808")])
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.stakeAddressInfo(address: try Address(from: .string(fixtureAddress)))
        }
    }

    @Test("An Ogmios reward balance of Int64.max is accepted")
    func rewardBalanceAtInt64MaxIsAccepted() async throws {
        let context = try await Self.rewardSummariesContext([Self.rewardSummary(lovelace: "9223372036854775807")])
        let infos = try await context.stakeAddressInfo(address: try Address(from: .string(fixtureAddress)))
        #expect(infos.first?.rewardAccountBalance == Int64.max)
    }

    // MARK: Registered DRep delegation

    static let dRepHashHex = "646d1b3ac94568a422b687db6c47acdf849f1674982ae4f9a494be43"

    @Test("An Ogmios registered DRep delegation is read from its hex hash and origin", arguments: ["script", "verificationKey"])
    func registeredDRepFromHex(_ origin: String) async throws {
        let dRep = #""delegateRepresentative":{"type":"registered","from":"\#(origin)","id":"\#(Self.dRepHashHex)"}"#
        let context = try await Self.rewardSummariesContext([Self.rewardSummary(extra: dRep)])
        let infos = try await context.stakeAddressInfo(address: try Address(from: .string(fixtureAddress)))
        let delegation = try #require(infos.first?.voteDelegation)
        let payload = Data(hex: Self.dRepHashHex)
        if origin == "script" {
            #expect(delegation == DRep(credential: .scriptHash(ScriptHash(payload: payload))))
        } else {
            #expect(delegation == DRep(credential: .verificationKeyHash(VerificationKeyHash(payload: payload))))
        }
    }

    // MARK: Stake credential kind

    static let scriptStakeHashHex = String(repeating: "ab", count: 28)

    /// Answers rewardAccountSummaries only for a credential sent under `scripts`,
    /// as a server keeping the two kinds apart does.
    static func kindAwareConnection() -> RecordingOgmiosHTTPConnection {
        RecordingOgmiosHTTPConnection { method, params in
            guard method == "queryLedgerState/rewardAccountSummaries" else { return nil }
            let scripts = params?["scripts"] as? [String] ?? []
            let keys = params?["keys"] as? [String] ?? []
            var summaries: [String] = []
            if scripts.contains(scriptStakeHashHex) {
                summaries.append(rewardSummary(credential: scriptStakeHashHex, from: "script", lovelace: "7"))
            }
            if keys.contains(fixtureStakeKeyHash) {
                summaries.append(rewardSummary(lovelace: "8"))
            }
            return rpc(method, result: "[" + summaries.joined(separator: ",") + "]")
        }
    }

    @Test("A script stake credential is queried under scripts, a key one under keys")
    func scriptStakeCredentialQueriedAsScript() async throws {
        let connection = Self.kindAwareConnection()
        let context = try await makeContext(connection)
        let scriptStaked = try Address(
            paymentPart: .verificationKeyHash(VerificationKeyHash(payload: Data(repeating: 0x01, count: 28))),
            stakingPart: .scriptHash(ScriptHash(payload: Data(hex: Self.scriptStakeHashHex))),
            network: .testnet)

        let scriptInfos = try await context.stakeAddressInfo(address: scriptStaked)
        #expect(scriptInfos.count == 1)
        #expect(scriptInfos.first?.rewardAccountBalance == 7)

        let keyInfos = try await context.stakeAddressInfo(address: try Address(from: .string(fixtureAddress)))
        #expect(keyInfos.count == 1)
        #expect(keyInfos.first?.rewardAccountBalance == 8)

        let sent = connection.params(of: "queryLedgerState/rewardAccountSummaries")
        #expect(sent.count == 2)
        #expect(sent.first??["scripts"] as? [String] == [Self.scriptStakeHashHex])
        #expect(sent.first??["keys"] == nil)
        #expect(sent.last??["keys"] as? [String] == [Self.fixtureStakeKeyHash])
        #expect(sent.last??["scripts"] == nil)
    }

    @Test("A reward summary for another credential is not reported for the address")
    func unrelatedRewardSummaryIgnored() async throws {
        let context = try await Self.rewardSummariesContext([
            Self.rewardSummary(credential: String(repeating: "cd", count: 28), lovelace: "1"),
            Self.rewardSummary(from: "script", lovelace: "2"),
            Self.rewardSummary(lovelace: "3"),
        ])
        let infos = try await context.stakeAddressInfo(address: try Address(from: .string(fixtureAddress)))
        #expect(infos.count == 1)
        #expect(infos.first?.rewardAccountBalance == 3)
    }

    // MARK: utxo(input:)

    static let requestedTxId = String(repeating: "39", count: 32)

    @Test("utxo(input:) ignores an Ogmios entry for another output")
    func utxoInputMismatchReturnsNil() async throws {
        let context = try await utxoContext([
            utxoEntry(txId: String(repeating: "ee", count: 32), index: 0),
            utxoEntry(txId: Self.requestedTxId, index: 1),
        ])
        let input = TransactionInput(
            transactionId: try TransactionId(from: .string(Self.requestedTxId)), index: 0)
        let result = try await context.utxo(input: input)
        #expect(result == nil)
    }

    @Test("utxo(input:) picks the Ogmios entry for the requested output")
    func utxoInputPicksMatchingEntry() async throws {
        let context = try await utxoContext([
            utxoEntry(txId: String(repeating: "ee", count: 32), index: 0),
            utxoEntry(txId: Self.requestedTxId, index: 0),
        ])
        let input = TransactionInput(
            transactionId: try TransactionId(from: .string(Self.requestedTxId)), index: 0)
        let found = try #require(try await context.utxo(input: input))
        #expect(found.0.input == input)
        #expect(found.isSpent == false)
    }

    // MARK: KES period info

    @Test("An Ogmios op-cert counter of Int.max throws instead of trapping")
    func opCertCounterAtIntMaxThrows() async throws {
        let pool = "pool14cwzrv0mtr68kp44t9fn5wplk9ku20g6rv98sxggd3azg60qukm"
        let body = rpc("queryLedgerState/operationalCertificates", result: #"{"\#(pool)":\#(Int.max)}"#)
        let context = try await makeContext(
            RecordingOgmiosHTTPConnection(overrides: ["queryLedgerState/operationalCertificates": body]))
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.kesPeriodInfo(pool: try PoolOperator(from: pool))
        }
    }

    @Test("The next Ogmios op-cert counter is one more than the chain's")
    func opCertCounterNext() async throws {
        let context = try await createMockOgmiosChainContext()
        let info = try await context.kesPeriodInfo(
            pool: try PoolOperator(from: "pool14cwzrv0mtr68kp44t9fn5wplk9ku20g6rv98sxggd3azg60qukm"))
        #expect(info.onChainOpCertCount == 6)
        #expect(info.nextChainOpCertCount == 7)
    }

    // MARK: stakePoolInfo strict

    @Test("Ogmios stakePoolInfo strict mode fails when the metadata cannot be fetched")
    func stakePoolInfoStrict() async throws {
        // A loopback port nothing listens on: the fetch fails at once, offline.
        let original = String(decoding: OgmiosMockData.stakePools, as: UTF8.self)
        let unreachable = original.replacingOccurrences(
            of: "https://example.com/pool-metadata.json", with: "http://127.0.0.1:1/pool-metadata.json")
        #expect(unreachable != original)
        let context = try await makeContext(
            RecordingOgmiosHTTPConnection(overrides: ["queryLedgerState/stakePools": Data(unreachable.utf8)]))
        let poolId = "pool1qqa8tkycj4zck4sy7n8mqr22x5g7tvm8hnp9st95wmuvvtw28th"

        await #expect(throws: (any Error).self) {
            _ = try await context.stakePoolInfo(poolId: poolId, strict: true)
        }
        let lenient = try await context.stakePoolInfo(poolId: poolId, strict: false)
        #expect(lenient.poolParams.poolMetadata?.url != nil)
        let defaulted = try await context.stakePoolInfo(poolId: poolId)
        #expect(defaulted.poolParams.poolMetadata?.url != nil)
    }

    // MARK: submitTxCBOR

    @Test("Ogmios submitTxCBOR returns the submitted transaction's own id")
    func submitReturnsLocalId() async throws {
        let context = try await createMockOgmiosChainContext()
        let cbor = Data(hex: try ChainFixtures.mapRedeemerTransactionHex())
        let id = try await context.submitTxCBOR(cbor: cbor)
        #expect(id == ChainFixtures.mapRedeemerTransactionId)
    }

    @Test("Ogmios submitTxCBOR throws when Ogmios echoes another transaction's id")
    func submitMismatchedEchoThrows() async throws {
        let other = String(repeating: "a3", count: 32)
        let body = rpc("submitTransaction", result: #"{"transaction":{"id":"\#(other)"}}"#)
        let context = try await makeContext(RecordingOgmiosHTTPConnection(overrides: ["submitTransaction": body]))
        let cbor = Data(hex: try ChainFixtures.mapRedeemerTransactionHex())
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.submitTxCBOR(cbor: cbor)
        }
    }

    @Test("Ogmios submitTxCBOR refuses bytes that are not a transaction")
    func submitNonTransactionThrows() async throws {
        let context = try await createMockOgmiosChainContext()
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.submitTxCBOR(cbor: Data(hex: "deadbeef01020304"))
        }
    }

    // MARK: era

    @Test("Ogmios era comes from the protocol version, not the mainnet epoch table")
    func eraFromProtocolVersion() async throws {
        // The mock is at epoch 1052 with protocol version 10: Conway.
        let context = try await createMockOgmiosChainContext(network: .preview)
        #expect(try await context.era() == .conway)
    }

    @Test("A devnet at an early epoch reports its era from the protocol version")
    func eraOnDevnetAtEarlyEpoch() async throws {
        // Epoch 5 is Byron in the mainnet table; a Babbage-version devnet is Babbage.
        let parameters = String(decoding: OgmiosMockData.protocolParameters, as: UTF8.self)
            .replacingOccurrences(of: #""version": {"major": 10, "minor": 0}"#, with: #""version": {"major": 8, "minor": 0}"#)
        #expect(parameters.contains(#""major": 8"#))
        let context = try await makeContext(
            RecordingOgmiosHTTPConnection(overrides: [
                "queryLedgerState/epoch": rpc("queryLedgerState/epoch", result: "5"),
                "queryLedgerState/protocolParameters": Data(parameters.utf8),
            ]))
        #expect(try await context.era() == .babbage)
    }
}
