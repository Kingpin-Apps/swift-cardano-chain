import BigInt
import Foundation
import OpenAPIRuntime
import SwiftCardanoCore
import SwiftYaciAPI
import Testing

@testable import SwiftCardanoChain

/// Regression tests for the Yaci DevKit findings of the swift-cardano-chain security audit.
@Suite("Audit fixes: Yaci DevKit")
struct AuditFixesYaciTests {

    private func makeContext(
        transport: MockYaciTransport = MockYaciTransport()
    ) throws -> YaciDevkitChainContext {
        try YaciDevkitChainContext(
            apiURL: "http://localhost:8080",
            network: .custom(42),
            client: Client(serverURL: URL(string: "http://localhost:8080")!, transport: transport),
            admin: MockYaciDevkitAdmin()
        )
    }

    private var indexedInput: TransactionInput {
        get throws {
            TransactionInput(
                transactionId: try TransactionId(from: .string(YaciMockData.utxoTxHash)), index: 0)
        }
    }

    // MARK: - utxo(input:) error statuses

    static let failingUtxoStatuses = [500, 503, 401]

    @Test("utxo(input:) throws on a provider error status instead of reporting not found",
          arguments: failingUtxoStatuses)
    func utxoErrorStatusThrows(_ status: Int) async throws {
        let context = try makeContext(transport: MockYaciTransport(failing: ["getUtxo": status]))
        let input = try indexedInput
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: input) }
    }

    @Test("utxo(input:) returns nil only for an explicit 404")
    func utxoNotFound() async throws {
        let context = try makeContext(transport: MockYaciTransport(failing: ["getUtxo": 404]))
        #expect(try await context.utxo(input: try indexedInput) == nil)
    }

    @Test("utxo(input:) still resolves an indexed output")
    func utxoResolves() async throws {
        let context = try makeContext()
        let result = try #require(try await context.utxo(input: try indexedInput))
        #expect(result.0.output.amount.coin == 1_000_000)
    }

    @Test("utxo(input:) throws on a 200 body with no owner address")
    func utxoMissingOwnerThrows() async throws {
        let body = #"{"tx_hash": "\#(YaciMockData.utxoTxHash)", "output_index": 0, "lovelace_amount": 1}"#
        let context = try makeContext(transport: MockYaciTransport(overrides: ["getUtxo": body]))
        let input = try indexedInput
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: input) }
    }

    // MARK: - stakeAddressInfo account failure

    @Test("stakeAddressInfo throws when the account endpoint fails, instead of reporting unregistered",
          arguments: [500, 404, 401])
    func stakeAccountFailureThrows(_ status: Int) async throws {
        let context = try makeContext(
            transport: MockYaciTransport(failing: ["getStakeAccountDetails": status]))
        let address = try Address(from: .string(YaciMockData.stakeAddress))
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.stakeAddressInfo(address: address)
        }
    }

    // MARK: - Certificate order within a slot

    /// A DRep that retires and re-registers in the same block, in that transaction order.
    private static func sameSlotDRepTransport(reregistrationTxIndex: String = "2") -> MockYaciTransport {
        MockYaciTransport(overrides: [
            "getDRepRegistrations": """
                [{"tx_hash": "d1", "tx_index": 0, "cert_index": 0, "type": "REG_DREP_CERT", "slot": 10,
                  "deposit": 500000000, "drep_hash": "\(YaciMockData.drepHex)", "cred_type": "ADDR_KEYHASH"},
                 {"tx_hash": "d3", "tx_index": \(reregistrationTxIndex), "cert_index": 0, "type": "REG_DREP_CERT",
                  "slot": 50, "deposit": 500000000, "drep_hash": "\(YaciMockData.drepHex)",
                  "cred_type": "ADDR_KEYHASH"}]
                """,
            "getDRepUpdates": "[]",
            "getDRepDeRegistrations": """
                [{"tx_hash": "d2", "tx_index": 1, "cert_index": 0, "type": "UNREG_DREP_CERT", "slot": 50,
                  "drep_hash": "\(YaciMockData.drepHex)", "cred_type": "ADDR_KEYHASH"}]
                """,
        ])
    }

    @Test("A DRep retired then re-registered in the same block is registered")
    func sameSlotDRepReregistration() async throws {
        let context = try makeContext(transport: Self.sameSlotDRepTransport())
        let info = try await context.drepInfo(drep: DRep.fromBech32(YaciMockData.drepBech32))
        #expect(info.status == .registered)
        #expect(info.active)

        let distribution = try await context.drepStakeDistribution()
        #expect(distribution.count == 1)
        #expect(distribution.first?.stake == 4_200_000)
    }

    @Test("A DRep certificate row without tx_index throws instead of sorting as 0")
    func certificateWithoutTxIndexThrows() async throws {
        let context = try makeContext(transport: Self.sameSlotDRepTransport(reregistrationTxIndex: "null"))
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.drepInfo(drep: DRep.fromBech32(YaciMockData.drepBech32))
        }
    }

    @Test("A stake address deregistered then re-registered in the same block is registered")
    func sameSlotStakeReregistration() async throws {
        let context = try makeContext(transport: MockYaciTransport(overrides: [
            "getStakeRegistrations": """
                [{"tx_hash": "s1", "tx_index": 0, "cert_index": 0, "slot": 40, "type": "STAKE_REGISTRATION",
                  "address": "\(YaciMockData.stakeAddress)"},
                 {"tx_hash": "s3", "tx_index": 3, "cert_index": 0, "slot": 90, "type": "REG_CERT",
                  "address": "\(YaciMockData.stakeAddress)"}]
                """,
            "getStakeDeRegistrations": """
                [{"tx_hash": "s2", "tx_index": 1, "cert_index": 0, "slot": 90, "type": "UNREG_CERT",
                  "address": "\(YaciMockData.stakeAddress)"}]
                """,
        ]))
        let info = try await context.stakeAddressInfo(
            address: try Address(from: .string(YaciMockData.stakeAddress)))
        #expect(info.first?.active == true)
    }

    @Test("Certificate order compares slot, then transaction index, then certificate index")
    func certificateOrderKey() throws {
        let earlier = try YaciDevkitChainContext.certificateOrder(Int64(50), Int32(1), Int64(5), "test")
        let later = try YaciDevkitChainContext.certificateOrder(Int64(50), Int32(2), Int64(0), "test")
        #expect(earlier < later)
        #expect(throws: CardanoChainError.self) {
            _ = try YaciDevkitChainContext.certificateOrder(nil, Int32(0), Int64(0), "test")
        }
        #expect(throws: CardanoChainError.self) {
            _ = try YaciDevkitChainContext.certificateOrder(Int64(1), Int32(0), Int64?.none, "test")
        }
    }

    // MARK: - kesPeriodInfo counter overflow

    @Test("kesPeriodInfo throws on an op-cert counter with no successor instead of trapping")
    func kesCounterOverflowThrows() async throws {
        let block = """
            {"number": 1234, "slot": 98765, "epoch": \(YaciMockData.currentEpoch),
             "slot_leader": "\(YaciMockData.poolAHex)", "op_cert_counter": "\(Int.max)"}
            """
        let context = try makeContext(transport: MockYaciTransport(overrides: ["getBlockByNumber": block]))
        let pool = try PoolOperator(from: YaciMockData.poolABech32)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.kesPeriodInfo(pool: pool, opCert: nil)
        }
    }

    // MARK: - submitTxCBOR id binding

    @Test("submitTxCBOR returns the submitted transaction's own id")
    func submitReturnsLocalId() async throws {
        let cbor = Data(hex: try ChainFixtures.mapRedeemerTransactionHex())
        let id = try await makeContext().submitTxCBOR(cbor: cbor)
        #expect(id == ChainFixtures.mapRedeemerTransactionId)
    }

    @Test("submitTxCBOR throws when Yaci echoes a different transaction id")
    func submitMismatchedEchoThrows() async throws {
        let cbor = Data(hex: try ChainFixtures.mapRedeemerTransactionHex())
        let echoed = "\"\(String(repeating: "ab", count: 32))\""
        let context = try makeContext(transport: MockYaciTransport(overrides: ["submitTx_1": echoed]))
        await #expect(throws: CardanoChainError.self) { _ = try await context.submitTxCBOR(cbor: cbor) }
    }

    @Test("submitTxCBOR throws on bytes that are not a transaction")
    func submitNonTransactionThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.submitTxCBOR(cbor: Data([0xde, 0xad, 0xbe, 0xef, 0x01, 0x02, 0x03, 0x04]))
        }
    }

    // MARK: - Output quantities

    private static func addressUtxoBody(lovelace: String, token: String) -> String {
        """
        [{"tx_hash": "\(YaciMockData.utxoTxHash)", "output_index": 0,
          "address": "\(YaciMockData.paymentAddress)",
          "amount": [{"unit": "lovelace", "quantity": "\(lovelace)"},
                     {"unit": "\(YaciMockData.policyId)\(YaciMockData.assetNameHex)", "quantity": "\(token)"}]}]
        """
    }

    static let badQuantities: [(lovelace: String, token: String)] = [
        ("1000000", "-5"),
        ("-1000000", "5"),
        ("1000000", "18446744073709551616"),
        ("99999999999999999999999", "5"),
    ]

    @Test("utxos(address:) rejects negative and over-Word64 output quantities", arguments: badQuantities)
    func utxosBadQuantityThrows(_ amounts: (lovelace: String, token: String)) async throws {
        let body = Self.addressUtxoBody(lovelace: amounts.lovelace, token: amounts.token)
        let context = try makeContext(transport: MockYaciTransport(overrides: ["getUtxos_1": body]))
        let address = try Address(from: .string(YaciMockData.paymentAddress))
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxos(address: address) }
    }

    @Test("utxos(address:) accepts the largest Word64 quantity")
    func utxosMaxQuantity() async throws {
        let body = Self.addressUtxoBody(lovelace: "1000000", token: String(UInt64.max))
        let context = try makeContext(transport: MockYaciTransport(overrides: ["getUtxos_1": body]))
        let utxos = try await context.utxos(address: try Address(from: .string(YaciMockData.paymentAddress)))
        let policy = ScriptHash(payload: Data(hex: YaciMockData.policyId))
        let name = try AssetName(payload: Data(hex: YaciMockData.assetNameHex))
        #expect(utxos.first?.output.amount.multiAsset[policy]?[name] == BigInt(UInt64.max))
    }

    @Test("utxo(input:) rejects a negative output quantity")
    func utxoNegativeQuantityThrows() async throws {
        let body = """
            {"tx_hash": "\(YaciMockData.utxoTxHash)", "output_index": 0,
             "owner_addr": "\(YaciMockData.paymentAddress)", "lovelace_amount": 1000000,
             "amounts": [{"unit": "\(YaciMockData.policyId)\(YaciMockData.assetNameHex)", "quantity": -5}]}
            """
        let context = try makeContext(transport: MockYaciTransport(overrides: ["getUtxo": body]))
        let input = try indexedInput
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: input) }
    }

    // MARK: - Native reference script hash

    @Test("A native reference script that does not hash to its listed hash is rejected")
    func nativeScriptHashMismatchThrows() async throws {
        let wrongHash = String(repeating: "33", count: 28)
        let transport = MockYaciTransport(referenceScript: (hash: wrongHash, type: "timelock", cbor: ""))
        let context = try makeContext(transport: transport)
        let address = try Address(from: .string(YaciMockData.paymentAddress))
        await #expect(throws: IncompleteListError<UTxO>.self) { _ = try await context.utxos(address: address) }
    }

    @Test("A native script is accepted only under its own hash")
    func nativeScriptHashCheck() throws {
        let json = try JSONDecoder().decode(LedgerJSON.self, from: Data(YaciMockData.nativeScriptJSON.utf8))
        let script = try ReferenceScripts.nativeScript(json: json, hash: YaciMockData.nativeScriptHash.uppercased())
        guard case .nativeScript = script else {
            Issue.record("Expected a native script")
            return
        }
        #expect(throws: CardanoChainError.self) {
            _ = try ReferenceScripts.nativeScript(json: json, hash: String(repeating: "ab", count: 28))
        }
    }

    // MARK: - Native scripts written in an unusual way

    @Test("A native script is read from the store's CBOR, so its encoding does not matter",
          arguments: ScriptCarrier.unusual.indices)
    func unusualNativeScript(_ index: Int) async throws {
        let written = ScriptCarrier.unusual[index].script
        let hash = try scriptHash(script: .nativeScript(NativeScript.fromCBOR(data: Data(hex: written)))).payload.toHex
        let transport = MockYaciTransport(referenceScript: (hash: hash, type: "timelock", cbor: written))
        let utxos = try await makeContext(transport: transport)
            .utxos(address: try Address(from: .string(YaciMockData.paymentAddress)))
        #expect(utxos.count == 2)
        let script = try #require(utxos.compactMap(\.output.script).first)
        #expect(try scriptHash(script: script).payload.toHex == hash)
    }

    @Test("A script that cannot be read leaves the other outputs in the error")
    func unreadableNativeScript() async throws {
        let transport = MockYaciTransport(
            referenceScript: (hash: String(repeating: "33", count: 28), type: "timelock", cbor: ""))
        let context = try makeContext(transport: transport)
        let error = await #expect(throws: IncompleteListError<UTxO>.self) {
            _ = try await context.utxos(address: try Address(from: .string(YaciMockData.paymentAddress)))
        }
        #expect(error?.readable.count == 1)
        #expect(error?.unreadable.count == 1)
    }

    // MARK: - Reply identity

    @Test("utxo(input:) refuses a reply about another output", arguments: [
        #""tx_hash": "\#(YaciMockData.spentTxHash)", "output_index": 0"#,
        #""tx_hash": "\#(YaciMockData.utxoTxHash)", "output_index": 1"#,
        #""output_index": 0"#,
    ])
    func otherOutput(_ identity: String) async throws {
        let body = #"{\#(identity), "owner_addr": "\#(YaciMockData.paymentAddress)", "lovelace_amount": 1000000}"#
        let context = try makeContext(transport: MockYaciTransport(overrides: ["getUtxo": body]))
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: try indexedInput) }
    }

    // MARK: - Votes in one block

    private static func vote(_ tx: String, slot: Int, index: Int, _ vote: String) -> String {
        """
        {"tx_hash": "\(String(repeating: tx, count: 32))", "slot": \(slot), "index": \(index), "vote": "\(vote)",
         "voter_type": "DREP_KEY_HASH", "voter_hash": "\(YaciMockData.drepHex)", "gov_action_index": 0}
        """
    }

    private func votes(_ rows: [String]) async throws -> GovActionVotes {
        let context = try makeContext(transport: MockYaciTransport(overrides: [
            "getVotingProceduresByGovActionProposalTx": "[" + rows.joined(separator: ",") + "]"]))
        return try await context.govActionVotes(govActionID: GovActionID(
            transactionID: try TransactionId(from: .string(YaciMockData.proposalTxHash)), govActionIndex: 0))
    }

    @Test("Different votes from two transactions of one block throw, in either order", arguments: [0, 1])
    func votesInOneBlock(_ index: Int) async throws {
        let rows = [Self.vote("aa", slot: 7, index: index, "NO"), Self.vote("bb", slot: 7, index: 0, "YES")]
        await #expect(throws: CardanoChainError.self) { _ = try await votes(rows) }
        await #expect(throws: CardanoChainError.self) { _ = try await votes(rows.reversed()) }
    }

    @Test("The later vote counts when its order is known, and equal votes need none")
    func orderedVotes() async throws {
        let no = Self.vote("aa", slot: 7, index: 1, "NO")
        for (rows, expected) in [
            // A later block.
            ([no, Self.vote("bb", slot: 8, index: 0, "YES")], Vote.yes),
            // One transaction.
            ([no, Self.vote("aa", slot: 7, index: 0, "YES")], .no),
            // Two transactions that agree.
            ([no, Self.vote("bb", slot: 7, index: 0, "NO")], .no),
            // Superseded by a later block, whatever came first.
            ([no, Self.vote("bb", slot: 7, index: 0, "YES"), Self.vote("cc", slot: 9, index: 0, "ABSTAIN")], .abstain),
        ] {
            #expect(try await votes(rows).dRepVotes.map(\.vote) == [expected])
            #expect(try await votes(rows.reversed()).dRepVotes.map(\.vote) == [expected])
        }
    }

    // MARK: - Evaluation

    @Test("An evaluation without a budget for every redeemer throws")
    func partialEvaluation() async throws {
        let context = try makeContext(transport: MockYaciTransport(overrides: [
            "evaluateTx": #"{"result": {"EvaluationResult": {"mint:0": {"memory": 1, "steps": 2}}}}"#]))
        #expect(try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["mint:0"])).count == 1)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["mint:0", "mint:1"]))
        }
    }
}
