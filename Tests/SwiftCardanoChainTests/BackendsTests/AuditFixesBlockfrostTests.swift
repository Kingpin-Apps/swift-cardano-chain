import BigInt
import Foundation
import HTTPTypes
import OpenAPIRuntime
import SwiftBlockfrostAPI
import SwiftCardanoCore
import SwiftCardanoNetwork
import Testing

@testable import SwiftCardanoChain

// MARK: - Helpers

/// Every request a scripted transport saw, in order.
private final class BlockfrostRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(operation: String, path: String)] = []

    func add(_ operation: String, _ path: String) {
        lock.withLock { entries.append((operation, path)) }
    }

    func paths(_ operation: String) -> [String] {
        lock.withLock { entries.filter { $0.operation == operation }.map(\.path) }
    }
}

/// Answers the operations `respond` returns a body for, and everything else
/// from `fallback`.
private struct ScriptedBlockfrostTransport: ClientTransport {
    typealias Responder = @Sendable (_ operation: String, _ request: HTTPRequest) throws -> Data?

    let respond: Responder
    let log = BlockfrostRequestLog()
    private let fallback: any ClientTransport

    init(fallback: any ClientTransport = MockTransport(), _ respond: @escaping Responder) {
        self.fallback = fallback
        self.respond = respond
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        log.add(operationID, request.path ?? "")
        if let data = try respond(operationID, request) {
            return (HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]), .init(data))
        }
        return try await fallback.send(request, body: body, baseURL: baseURL, operationID: operationID)
    }
}

/// A query parameter of a request.
private func queryValue(_ request: HTTPRequest, _ name: String) -> String? {
    URLComponents(string: request.path ?? "")?.queryItems?.first { $0.name == name }?.value
}

private func blockfrostContext(
    _ transport: ScriptedBlockfrostTransport, network: SwiftCardanoCore.Network = .preview
) async throws -> BlockFrostChainContext {
    try await BlockFrostChainContext(
        projectId: "fake-project-id",
        network: network,
        client: Client(
            serverURL: URL(string: "https://cardano-\(network.description).blockfrost.io/api/v0")!,
            transport: transport
        )
    )
}

private func json(_ text: String) -> Data { Data(text.utf8) }

private let poolBech32 = "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy"


private let testAddress =
    "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"

/// `count` address UTxO rows, output indexes starting at `first`.
private func utxoRows(_ count: Int, first: Int = 0, assetQuantity: String? = nil) -> Data {
    let rows = (first..<(first + count)).map { index in
        let asset = assetQuantity.map {
            #", {"unit": "b0d07d45fe9514f80213f4020e5a61241458be626841cde717cb38a76e7574636f696e", "quantity": "\#($0)"}"#
        } ?? ""
        return """
            {"address": "\(testAddress)",
             "tx_hash": "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58",
             "tx_index": \(index), "output_index": \(index),
             "amount": [{"unit": "lovelace", "quantity": "1000000"}\(asset)],
             "block": "123456", "data_hash": null, "inline_datum": null, "reference_script_hash": null}
            """
    }
    return json("[" + rows.joined(separator: ",") + "]")
}


/// A distinct 28-byte hash for `n`.
private func hash28(_ n: Int) -> Data {
    var bytes = [UInt8](repeating: 0x11, count: 28)
    bytes[26] = UInt8(n >> 8)
    bytes[27] = UInt8(n & 0xff)
    return Data(bytes)
}

/// A distinct 32-byte transaction hash, in hex, for `n`.
private func txHashHex(_ n: Int) -> String {
    String(repeating: "ab", count: 30) + String(format: "%04x", n)
}

private func poolId(_ n: Int) throws -> String {
    try PoolOperator(from: hash28(n)).toBech32()
}

private func stakeAddress(_ n: Int) throws -> String {
    try Address(stakingPart: .verificationKeyHash(VerificationKeyHash(payload: hash28(n))), network: .testnet)
        .toBech32()
}

/// Proposal vote rows: `(role, voter, vote)`.
private func voteRows(_ rows: [(String, String, String)]) -> Data {
    json("[" + rows.enumerated().map { n, row in
        """
        {"tx_hash": "\(txHashHex(n))", "cert_index": 0,
         "voter_role": "\(row.0)", "voter": "\(row.1)", "vote": "\(row.2)"}
        """
    }.joined(separator: ",") + "]")
}

private let proposalID = GovActionID(
    transactionID: TransactionId(payload: Data(hex: "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531")),
    govActionIndex: 1
)

/// Serves `rows` (page 1) and `rest` (page 2) for `operation`.
private func twoPages(_ operation: String, _ first: @escaping @Sendable () throws -> Data,
                      _ second: @escaping @Sendable () throws -> Data) -> ScriptedBlockfrostTransport {
    ScriptedBlockfrostTransport { op, request in
        guard op == operation else { return nil }
        switch queryValue(request, "page") {
        case "1": return try first()
        case "2": return try second()
        default: return json("[]")
        }
    }
}

/// Every request for `operation` asked for 100 rows of page 1, 2, … in chain order.
private func expectPaged(_ transport: ScriptedBlockfrostTransport, _ operation: String, pages: Int) {
    let paths = transport.log.paths(operation)
    #expect(paths.count == pages)
    for (n, path) in paths.enumerated() {
        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: path)
        #expect(queryValue(request, "count") == "100")
        #expect(queryValue(request, "page") == "\(n + 1)")
        #expect(queryValue(request, "order") == "asc")
    }
}


/// A signed transaction (the one BlockfrostTests submits).
private let signedTxHex = "84a70081825820b35a4ba9ef3ce21adcd6879d08553642224304704d206c74d3ffb3e6eed3ca28000d80018182581d60cc30497f4ff962f4c1dca54cceefe39f86f1d7179668009f8eb71e598200a1581cec8b7d1dd0b124e8333d3fa8d818f6eac068231a287554e9ceae490ea24f5365636f6e6454657374746f6b656e1a009896804954657374746f6b656e1a00989680021a000493e00e8009a1581cec8b7d1dd0b124e8333d3fa8d818f6eac068231a287554e9ceae490ea24f5365636f6e6454657374746f6b656e1a009896804954657374746f6b656e1a00989680075820592a2df0e091566969b3044626faa8023dabe6f39c78f33bed9e105e55159221a200828258206443a101bdb948366fc87369336224595d36d8b0eee5602cba8b81a024e584735840846f408dee3b101fda0f0f7ca89e18b724b7ca6266eb29775d3967d6920cae7457accb91def9b77571e15dd2ede38b12cf92496ce7382fa19eb90ab7f73e49008258205797dc2cc919dfec0bb849551ebdf30d96e5cbe0f33f734a87fe826db30f7ef95840bdc771aa7b8c86a8ffcbe1b7a479c68503c8aa0ffde8059443055bf3e54b92f4fca5e0b9ca5bb11ab23b1390bb9ffce414fa398fc0b17f4dc76fe9f7e2c99c09018182018482051a075bcd1582041a075bcd0c8200581c9139e5c0a42f0f2389634c3dd18dc621f5594c5ba825d9a8883c66278200581c835600a2be276a18a4bebf0225d728f090f724f4c0acd591d066fa6ff5d90103a100a11902d1a16b7b706f6c6963795f69647da16d7b706f6c6963795f6e616d657da66b6465736372697074696f6e6a3c6f7074696f6e616c3e65696d6167656a3c72657175697265643e686c6f636174696f6ea367617277656176656a3c6f7074696f6e616c3e6568747470736a3c6f7074696f6e616c3e64697066736a3c72657175697265643e646e616d656a3c72657175697265643e667368613235366a3c72657175697265643e64747970656a3c72657175697265643e"

// MARK: - Tests

@Suite("Blockfrost audit fixes")
struct AuditFixesBlockfrostTests {

    // MARK: kesPeriodInfo

    @Test("kesPeriodInfo throws when the pool has never minted a block")
    func kesPeriodInfoNoBlocks() async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "get/pools/{pool_id}/blocks" ? json("[]") : nil
        }
        let context = try await blockfrostContext(transport)
        let pool = try PoolOperator(from: poolBech32)
        await #expect {
            _ = try await context.kesPeriodInfo(pool: pool, opCert: nil)
        } throws: { error in
            guard case .blockfrostError = error as? CardanoChainError else { return false }
            return true
        }
    }

    @Test("kesPeriodInfo throws instead of trapping on an Int.max op-cert counter")
    func kesPeriodInfoCounterOverflow() async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            guard operation == "get/blocks/{hash_or_number}" else { return nil }
            return try JSONEncoder().encode(
                Components.Schemas.BlockContent(
                    time: 1, height: 1, hash: "abcd", slot: 1, epoch: 1, epochSlot: 1,
                    slotLeader: poolBech32, size: 1, txCount: 0, output: "0", fees: "0",
                    blockVrf: "vrf_vk1test", opCertCounter: "\(Int.max)",
                    previousBlock: nil, nextBlock: nil, confirmations: 1
                )
            )
        }
        let context = try await blockfrostContext(transport)
        let pool = try PoolOperator(from: poolBech32)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.kesPeriodInfo(pool: pool, opCert: nil)
        }
    }

    // MARK: utxos(address:)

    @Test("utxos(address:) reads every page, 100 at a time in chain order")
    func utxosPaged() async throws {
        let transport = ScriptedBlockfrostTransport { operation, request in
            guard operation == "get/addresses/{address}/utxos" else { return nil }
            switch queryValue(request, "page") {
            case "1": return utxoRows(100)
            case "2": return utxoRows(1, first: 100)
            default: return json("[]")
            }
        }
        let context = try await blockfrostContext(transport)
        let utxos = try await context.utxos(address: try Address(from: .string(testAddress)))

        #expect(utxos.count == 101)
        #expect(Set(utxos.map(\.input.index)).count == 101)
        let paths = transport.log.paths("get/addresses/{address}/utxos")
        #expect(paths.count == 2)
        for (n, path) in paths.enumerated() {
            let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: path)
            #expect(queryValue(request, "count") == "100")
            #expect(queryValue(request, "page") == "\(n + 1)")
            #expect(queryValue(request, "order") == "asc")
        }
    }

    @Test("utxos(address:) throws rather than truncating past the page cap")
    func utxosPageCap() async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "get/addresses/{address}/utxos" ? utxoRows(100) : nil
        }
        let context = try await blockfrostContext(transport)
        await context.setMaxPages(2)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(testAddress)))
        }
        #expect(transport.log.paths("get/addresses/{address}/utxos").count == 2)
    }

    // MARK: Governance lists

    @Test("govActionVotes reads every page of votes")
    func govActionVotesPaged() async throws {
        let operation = "get/governance/proposals/{tx_hash}/{cert_index}/votes"
        let transport = twoPages(operation,
            { voteRows(try (0..<100).map { ("spo", try poolId($0), "yes") }) },
            { voteRows([("spo", try poolId(100), "no")]) })
        let context = try await blockfrostContext(transport)
        let votes = try await context.govActionVotes(govActionID: proposalID)

        #expect(votes.stakePoolVotes.count == 101)
        expectPaged(transport, operation, pages: 2)
    }

    @Test("govActionsAll reads every page of proposals")
    func govActionsAllPaged() async throws {
        let operation = "get/governance/proposals"
        @Sendable func proposals(_ range: Range<Int>) -> Data {
            json("[" + range.map {
                #"{"id": "gov_action\#($0)", "tx_hash": "\#(txHashHex($0))", "cert_index": 0, "governance_type": "treasury_withdrawals"}"#
            }.joined(separator: ",") + "]")
        }
        let transport = twoPages(operation, { proposals(0..<100) }, { proposals(100..<101) })
        let context = try await blockfrostContext(transport)
        let all = try await context.govActionsAll()

        #expect(all.count == 101)
        #expect(all.map { $0.govActionId.transactionID.payload.toHex } == (0..<101).map(txHashHex))
        expectPaged(transport, operation, pages: 2)
    }

    @Test("govActionInfo reads every page of treasury withdrawals")
    func treasuryWithdrawalsPaged() async throws {
        let operation = "get/governance/proposals/{tx_hash}/{cert_index}/withdrawals"
        @Sendable func withdrawals(_ range: Range<Int>) throws -> Data {
            json("[" + (try range.map {
                #"{"stake_address": "\#(try stakeAddress($0))", "amount": "1000"}"#
            }).joined(separator: ",") + "]")
        }
        let transport = twoPages(operation, { try withdrawals(0..<100) }, { try withdrawals(100..<101) })
        let context = try await blockfrostContext(transport)
        let info = try await context.govActionInfo(govActionID: proposalID)

        guard case .treasuryWithdrawalsAction(let action)? = info.govAction else {
            Issue.record("Expected a treasury withdrawals action")
            return
        }
        #expect(action.withdrawals.count == 101)
        expectPaged(transport, operation, pages: 2)
    }

    @Test("govActionVotes keeps only each voter's latest vote")
    func govActionVotesLatestPerVoter() async throws {
        let operation = "get/governance/proposals/{tx_hash}/{cert_index}/votes"
        let cc1 = CommitteeHotCredential(credential: .verificationKeyHash(VerificationKeyHash(payload: hash28(1))))
        let cc2 = CommitteeHotCredential(credential: .verificationKeyHash(VerificationKeyHash(payload: hash28(2))))
        let drep = DRep(credential: .verificationKeyHash(VerificationKeyHash(payload: hash28(3))))
        let rows: [(String, String, String)] = [
            ("constitutional_committee", try cc1.toBech32(), "yes"),
            ("drep", try drep.toBech32(), "yes"),
            ("spo", try poolId(4), "yes"),
            ("constitutional_committee", try cc2.toBech32(), "abstain"),
            ("constitutional_committee", try cc1.toBech32(), "no"),
            ("drep", try drep.toBech32(), "abstain"),
            ("spo", try poolId(4), "no"),
        ]
        let transport = ScriptedBlockfrostTransport { op, _ in op == operation ? voteRows(rows) : nil }
        let context = try await blockfrostContext(transport)
        let votes = try await context.govActionVotes(govActionID: proposalID)

        #expect(votes.committeeVotes.map(\.credential) == [cc1, cc2])
        #expect(votes.committeeVotes.map(\.vote) == [.no, .abstain])
        #expect(votes.dRepVotes.count == 1)
        #expect(votes.dRepVotes.first?.vote == .abstain)
        #expect(votes.stakePoolVotes.count == 1)
        #expect(votes.stakePoolVotes.first?.vote == Vote.no)
    }

    // MARK: stakePoolInfo

    @Test("stakePoolInfo(poolId:strict: true) throws when the pool metadata cannot be fetched")
    func stakePoolInfoStrict() async throws {
        // Nothing listens on the discard port, so the fetch fails at once.
        let transport = ScriptedBlockfrostTransport(fallback: BlockfrostPoolMockTransport()) { operation, _ in
            guard operation == "get/pools/{pool_id}/metadata" else { return nil }
            return json("""
                {"pool_id": "\(poolBech32)", "hex": "0f292fcaa02b8b2f9b3c8f9fd8e0bb21abedb692a6d5058df3ef2735",
                 "url": "http://127.0.0.1:9/metadata.json",
                 "hash": "9a1c27f8a16e560a3b6d574e0fe6e573c15e3b6f65cf8e0f7c2c31f5e9fc2b4a",
                 "ticker": "TEST", "name": "Test Pool", "description": "A test pool", "homepage": "https://example.com"}
                """)
        }
        let context = try await blockfrostContext(transport)

        await #expect(throws: (any Error).self) {
            _ = try await context.stakePoolInfo(poolId: poolBech32, strict: true)
        }
        let lenient = try await context.stakePoolInfo(poolId: poolBech32, strict: false)
        #expect(lenient.poolParams.poolMetadata?.url != nil)
        let defaulted = try await context.stakePoolInfo(poolId: poolBech32)
        #expect(defaulted.poolParams.poolMetadata?.url != nil)
    }

    // MARK: submitTxCBOR

    @Test("submitTxCBOR returns the id of the submitted bytes when Blockfrost echoes it")
    func submitReturnsLocalId() async throws {
        let cbor = Data(hex: signedTxHex)
        let localId = try #require(try Transaction.fromCBOR(data: cbor).id).payload.toHex
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "post/tx/submit" ? try JSONEncoder().encode(localId.uppercased()) : nil
        }
        let context = try await blockfrostContext(transport)
        #expect(try await context.submitTxCBOR(cbor: cbor) == localId)
    }

    @Test("submitTxCBOR throws when Blockfrost echoes another transaction's id")
    func submitRejectsMismatchedEcho() async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "post/tx/submit" ? try JSONEncoder().encode(String(repeating: "0", count: 64)) : nil
        }
        let context = try await blockfrostContext(transport)
        await #expect {
            _ = try await context.submitTxCBOR(cbor: Data(hex: signedTxHex))
        } throws: { error in
            guard case .transactionFailed = error as? CardanoChainError else { return false }
            return true
        }
    }

    @Test("submitTxCBOR throws on bytes that are not a transaction")
    func submitRejectsNonTransaction() async throws {
        let context = try await blockfrostContext(ScriptedBlockfrostTransport { _, _ in nil })
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.submitTxCBOR(cbor: Data(hex: "deadbeef01020304"))
        }
    }

    // MARK: evaluateTxCBOR

    static let evaluationResult = #"{"EvaluationResult": {"spend:0": {"memory": 1700, "steps": 476468}}}"#

    @Test("evaluateTxCBOR reads an EvaluationResult under result or at the top level", arguments: [
        #"{"type": "jsonwsp/response", "version": "1.0", "servicename": "ogmios", "methodname": "EvaluateTx", "result": \#(evaluationResult)}"#,
        evaluationResult,
    ])
    func evaluateResult(_ body: String) async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "post/utils/txs/evaluate" ? json(body) : nil
        }
        let context = try await blockfrostContext(transport)
        let units = try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["spend:0"]))
        let key = try LedgerValues.redeemerKey("spend:0", "test")
        #expect(units.count == 1)
        #expect(units[key]?.mem == 1700)
        #expect(units[key]?.steps == 476468)
    }

    @Test("evaluateTxCBOR throws on an EvaluationFailure", arguments: [
        #"{"type": "jsonwsp/response", "result": {"EvaluationFailure": {"ScriptFailures": {"spend:0": [{"validatorFailed": {"error": "boom"}}]}}}}"#,
        #"{"EvaluationFailure": {"ScriptFailures": {}}}"#,
    ])
    func evaluateFailure(_ body: String) async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "post/utils/txs/evaluate" ? json(body) : nil
        }
        let context = try await blockfrostContext(transport)
        await #expect {
            _ = try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["spend:0"]))
        } throws: { error in
            guard case .transactionFailed = error as? CardanoChainError else { return false }
            return true
        }
    }

    @Test("evaluateTxCBOR throws on a response that is not an evaluation result", arguments: [
        #"{"type": "jsonwsp/fault", "fault": {"code": "client", "string": "bad"}}"#,
        #"{}"#,
        #"{"result": {"EvaluationResult": {"spend:0": "lots"}}}"#,
    ])
    func evaluateUnknownShape(_ body: String) async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "post/utils/txs/evaluate" ? json(body) : nil
        }
        let context = try await blockfrostContext(transport)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["spend:0"]))
        }
    }

    // MARK: Output token quantities

    static let badQuantities = ["-5", "18446744073709551616"]

    @Test("utxos(address:) throws on a negative or over-Word64 asset quantity", arguments: badQuantities)
    func utxosBadQuantity(_ quantity: String) async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "get/addresses/{address}/utxos" ? utxoRows(1, assetQuantity: quantity) : nil
        }
        let context = try await blockfrostContext(transport)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(testAddress)))
        }
    }

    @Test("utxos(address:) reads a UInt64.max asset quantity")
    func utxosMaxQuantity() async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "get/addresses/{address}/utxos" ? utxoRows(1, assetQuantity: "\(UInt64.max)") : nil
        }
        let context = try await blockfrostContext(transport)
        let utxos = try await context.utxos(address: try Address(from: .string(testAddress)))
        let quantities = utxos[0].output.amount.multiAsset.data.values.flatMap { $0.data.values }
        #expect(quantities == [BigInt(UInt64.max)])
    }

    @Test("utxo(input:) throws on a negative or over-Word64 asset quantity", arguments: badQuantities)
    func utxoInputBadQuantity(_ quantity: String) async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            guard operation == "get/txs/{hash}/utxos" else { return nil }
            return json("""
                {"hash": "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58",
                 "inputs": [],
                 "outputs": [{"address": "\(testAddress)",
                   "amount": [{"unit": "lovelace", "quantity": "5000000"},
                              {"unit": "b0d07d45fe9514f80213f4020e5a61241458be626841cde717cb38a76e7574636f696e", "quantity": "\(quantity)"}],
                   "output_index": 0, "data_hash": null, "inline_datum": null, "collateral": false,
                   "reference_script_hash": null, "consumed_by_tx": null}]}
                """)
        }
        let context = try await blockfrostContext(transport)
        let input = TransactionInput(
            transactionId: try TransactionId(from: .string("39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58")),
            index: 0)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxo(input: input)
        }
    }

    // MARK: Native reference scripts

    @Test("A native reference script that does not hash to the listed hash throws")
    func nativeScriptHashMismatch() async throws {
        let listed = String(repeating: "33", count: 28)
        let transport = ScriptedBlockfrostTransport(fallback: BlockfrostNativeScriptMockTransport()) { operation, _ in
            guard operation == "get/addresses/{address}/utxos" else { return nil }
            return json("""
                [{"address": "\(testAddress)",
                  "tx_hash": "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58",
                  "tx_index": 0, "output_index": 0,
                  "amount": [{"unit": "lovelace", "quantity": "1000000"}],
                  "block": "123456", "data_hash": null, "inline_datum": null,
                  "reference_script_hash": "\(listed)"}]
                """)
        }
        let context = try await blockfrostContext(transport)
        await #expect(throws: IncompleteListError<UTxO>.self) {
            _ = try await context.utxos(address: try Address(from: .string(testAddress)))
        }
    }

    @Test("A native reference script that hashes to the listed hash is returned")
    func nativeScriptHashMatch() async throws {
        let context = try await blockfrostContext(
            ScriptedBlockfrostTransport(fallback: BlockfrostNativeScriptMockTransport()) { _, _ in nil })
        let utxos = try await context.utxos(address: try Address(from: .string(testAddress)))
        let script = try #require(utxos.first?.output.script)
        #expect(try scriptHash(script: script).payload.toHex == BlockfrostNativeScriptMockTransport.scriptHash)
    }

    // MARK: era

    @Test("era() follows the protocol version, not the mainnet epoch table", arguments: [
        SwiftCardanoCore.Network.preview, .preprod, .mainnet,
    ])
    func eraFromProtocolVersion(_ network: SwiftCardanoCore.Network) async throws {
        // Epoch 5 is Byron on mainnet's table; the served protocol version (10) is Conway.
        let transport = ScriptedBlockfrostTransport { operation, _ in
            guard operation == "get/epochs/latest" else { return nil }
            return try JSONEncoder().encode(
                Components.Schemas.EpochContent(
                    epoch: 5, startTime: 0, endTime: Int(Date().timeIntervalSince1970) + 3600,
                    firstBlockTime: 0, lastBlockTime: 0, blockCount: 0, txCount: 0,
                    output: "0", fees: "0", activeStake: nil
                ))
        }
        let context = try await blockfrostContext(transport, network: network)
        #expect(try await context.era() == .conway)
    }
}

// MARK: - Addresses never seen on chain

/// Answers the address-UTxO route with `status` on the listed pages and an empty
/// list on the rest; everything else goes to `MockTransport`.
private struct AddressUtxoStatusTransport: ClientTransport {
    let status: HTTPResponse.Status
    let pages: Set<String>
    let firstPage: Data?

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard operationID == "get/addresses/{address}/utxos" else {
            return try await MockTransport().send(request, body: body, baseURL: baseURL, operationID: operationID)
        }
        let page = queryValue(request, "page") ?? "1"
        let headers: HTTPFields = [.contentType: "application/json"]
        if pages.contains(page) {
            let error = #"{"status_code":\#(status.code),"error":"Not Found","message":"The requested component has not been found."}"#
            return (HTTPResponse(status: status, headerFields: headers), .init(error))
        }
        if page == "1", let firstPage { return (HTTPResponse(status: .ok, headerFields: headers), .init(firstPage)) }
        return (HTTPResponse(status: .ok, headerFields: headers), .init("[]"))
    }
}

@Suite("Blockfrost unused addresses")
struct BlockfrostUnusedAddressTests {
    private func context(_ transport: AddressUtxoStatusTransport) async throws -> BlockFrostChainContext {
        try await BlockFrostChainContext(
            projectId: "fake-project-id",
            network: .preview,
            client: Client(
                serverURL: URL(string: "https://cardano-preview.blockfrost.io/api/v0")!,
                transport: transport
            )
        )
    }

    @Test("utxos(address:) is empty for an address Blockfrost has never seen (404)")
    func notFoundIsEmpty() async throws {
        let transport = AddressUtxoStatusTransport(status: .notFound, pages: ["1"], firstPage: nil)
        let utxos = try await context(transport).utxos(address: try Address(from: .string(testAddress)))
        #expect(utxos.isEmpty)
    }

    @Test("utxos(address:) still throws on other errors", arguments: [400, 403, 500])
    func otherErrorsThrow(code: Int) async throws {
        let transport = AddressUtxoStatusTransport(status: .init(code: code), pages: ["1"], firstPage: nil)
        let chain = try await context(transport)
        await #expect(throws: CardanoChainError.self) {
            _ = try await chain.utxos(address: try Address(from: .string(testAddress)))
        }
    }

    @Test("utxos(address:) throws on a 404 after the first page")
    func notFoundOnLaterPageThrows() async throws {
        let transport = AddressUtxoStatusTransport(status: .notFound, pages: ["2"], firstPage: utxoRows(100))
        let chain = try await context(transport)
        await #expect(throws: CardanoChainError.self) {
            _ = try await chain.utxos(address: try Address(from: .string(testAddress)))
        }
    }
}

// MARK: - Stake addresses never registered

/// Answers the stake-account route with `status`; everything else goes to `MockTransport`.
private struct StakeAccountStatusTransport: ClientTransport {
    let status: HTTPResponse.Status

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard operationID == "get/accounts/{stake_address}" else {
            return try await MockTransport().send(request, body: body, baseURL: baseURL, operationID: operationID)
        }
        let headers: HTTPFields = [.contentType: "application/json"]
        let error = #"{"status_code":\#(status.code),"error":"Not Found","message":"The requested component has not been found."}"#
        return (HTTPResponse(status: status, headerFields: headers), .init(error))
    }
}

@Suite("Blockfrost unregistered stake addresses")
struct BlockfrostUnregisteredStakeTests {
    private func context(_ status: HTTPResponse.Status) async throws -> BlockFrostChainContext {
        try await BlockFrostChainContext(
            projectId: "fake-project-id",
            network: .preview,
            client: Client(
                serverURL: URL(string: "https://cardano-preview.blockfrost.io/api/v0")!,
                transport: StakeAccountStatusTransport(status: status)
            )
        )
    }

    @Test("stakeAddressInfo(address:) is empty for a stake address Blockfrost has never seen (404)")
    func notFoundIsEmpty() async throws {
        let info = try await context(.notFound).stakeAddressInfo(address: try Address(from: .string(try stakeAddress(1))))
        #expect(info.isEmpty)
    }

    @Test("stakeAddressInfo(address:) still throws on other errors", arguments: [400, 403, 500])
    func otherErrorsThrow(code: Int) async throws {
        let chain = try await context(.init(code: code))
        await #expect(throws: CardanoChainError.self) {
            _ = try await chain.stakeAddressInfo(address: try Address(from: .string(try stakeAddress(1))))
        }
    }

    @Test("evaluateTxCBOR throws unless every redeemer has one budget that is not negative", arguments: [
        #"{"result": {"EvaluationResult": {}}}"#,
        #"{"result": {"EvaluationResult": {"mint:0": {"memory": 1, "steps": 2}}}}"#,
        #"{"result": {"EvaluationResult": {"mint:0": {"memory": 1, "steps": 2}, "mint:1": {"memory": -1700, "steps": -476468}}}}"#,
    ])
    func incompleteEvaluation(_ body: String) async throws {
        let transport = ScriptedBlockfrostTransport { operation, _ in
            operation == "post/utils/txs/evaluate" ? json(body) : nil
        }
        let context = try await blockfrostContext(transport)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["mint:0", "mint:1"]))
        }
    }

    // MARK: Native scripts written in an unusual way

    private func carrierTransport(_ carrier: ScriptCarrier, cbor: String?) -> ScriptedBlockfrostTransport {
        func row(_ tx: String, _ index: Int, _ script: String) -> String {
            """
            {"address": "\(testAddress)", "tx_hash": "\(tx)", "tx_index": \(index), "output_index": \(index),
             "amount": [{"unit": "lovelace", "quantity": "1200000"}], "block": "b", "data_hash": null,
             "inline_datum": null, "reference_script_hash": \(script)}
            """
        }
        let rows = "[" + row(String(repeating: "39", count: 32), 4, "null") + ","
            + row(carrier.id, 0, "\"\(carrier.hash)\"") + "]"
        return ScriptedBlockfrostTransport(fallback: BlockfrostNativeScriptMockTransport()) { operation, _ in
            switch operation {
            case "get/addresses/{address}/utxos": json(rows)
            case "get/txs/{hash}/cbor": json(#"{"cbor": "\#(cbor ?? "84a0")"}"#)
            case "get/scripts/{script_hash}/json": json(#"{"json": \#(ScriptCarrier.unusual[0].json)}"#)
            default: nil
            }
        }
    }

    @Test("A native script is read as it was written, whatever its encoding or depth",
          arguments: ScriptCarrier.unusual.indices)
    func unusualNativeScript(_ index: Int) async throws {
        let carrier = try ScriptCarrier(script: ScriptCarrier.unusual[index].script, at: testAddress)
        let context = try await blockfrostContext(carrierTransport(carrier, cbor: carrier.cbor.toHex))
        let utxos = try await context.utxos(address: carrier.address)
        #expect(utxos.count == 2)
        let script = try #require(utxos.first { $0.input == carrier.input }?.output.script)
        #expect(try scriptHash(script: script).payload.toHex == carrier.hash)
    }

    @Test("A script that cannot be read leaves the other outputs in the error")
    func unreadableNativeScript() async throws {
        let carrier = try ScriptCarrier(script: ScriptCarrier.unusual[0].script, at: testAddress)
        let context = try await blockfrostContext(carrierTransport(carrier, cbor: nil))
        let error = await #expect(throws: IncompleteListError<UTxO>.self) {
            _ = try await context.utxos(address: carrier.address)
        }
        #expect(error?.readable.map(\.input.index) == [4])
        #expect(error?.unreadable.map(\.id) == ["\(carrier.id)#0"])
    }

    // MARK: Replies about something else, or with a row twice

    @Test("A UTxO list that names an output twice throws")
    func repeatedOutput() async throws {
        let row = """
            {"address": "\(testAddress)", "tx_hash": "\(String(repeating: "39", count: 32))", "tx_index": 0,
             "output_index": 0, "amount": [{"unit": "lovelace", "quantity": "1200000"}], "block": "b",
             "data_hash": null, "inline_datum": null, "reference_script_hash": null}
            """
        let context = try await blockfrostContext(ScriptedBlockfrostTransport { operation, _ in
            operation == "get/addresses/{address}/utxos" ? json("[\(row), \(row)]") : nil
        })
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(testAddress)))
        }
    }

    @Test("utxo(input:) refuses the outputs of another transaction")
    func otherTransaction() async throws {
        // The reply of the mock transport is about 39a7…, whichever transaction is asked for.
        let context = try await blockfrostContext(ScriptedBlockfrostTransport { _, _ in nil })
        func input(_ hash: String) throws -> TransactionInput {
            TransactionInput(transactionId: try TransactionId(from: .string(hash)), index: 0)
        }
        let asked = "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58"
        #expect(try await context.utxo(input: input(asked)) != nil)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxo(input: input(String(repeating: "39", count: 32)))
        }
    }
}

// MARK: - Pool metadata requests that fail

/// Answers a pool's metadata request with a status.
private struct MetadataStatusTransport: ClientTransport {
    let status: Int
    let body: String?

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard operationID == "get/pools/{pool_id}/metadata" else {
            return try await BlockfrostPoolMockTransport()
                .send(request, body: body, baseURL: baseURL, operationID: operationID)
        }
        return (
            HTTPResponse(status: .init(code: status), headerFields: [.contentType: "application/json"]),
            self.body.map { HTTPBody(Data($0.utf8)) }
        )
    }
}

@Suite("Blockfrost pool metadata requests")
struct BlockfrostPoolMetadataStatusTests {
    private func pool(_ status: Int, _ body: String?, strict: Bool) async throws -> StakePoolInfo {
        let context = try await BlockFrostChainContext(
            projectId: "fake-project-id", network: .preview,
            client: Client(
                serverURL: URL(string: "https://cardano-preview.blockfrost.io/api/v0")!,
                transport: MetadataStatusTransport(status: status, body: body)))
        return try await context.stakePoolInfo(poolId: poolBech32, strict: strict)
    }

    private static func failure(_ status: Int) -> String {
        #"{"status_code":\#(status),"error":"Error","message":"no"}"#
    }

    @Test("A metadata request that fails throws when strict, and leaves the metadata out when not",
          arguments: [403, 429, 500, 503])
    func failed(_ status: Int) async throws {
        await #expect(throws: (any Error).self) { _ = try await pool(status, Self.failure(status), strict: true) }
        #expect(try await pool(status, Self.failure(status), strict: false).poolParams.poolMetadata == nil)
    }

    @Test("A pool without metadata is read, strict or not", arguments: [404, 200])
    func none(_ status: Int) async throws {
        let body = status == 200 ? "{}" : Self.failure(status)
        for strict in [true, false] {
            #expect(try await pool(status, body, strict: strict).poolParams.poolMetadata == nil)
        }
    }
}
