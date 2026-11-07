import BigInt
import Foundation
import HTTPTypes
import OpenAPIRuntime
import SwiftBlockfrostAPI
import SwiftCardanoCore
import SwiftCardanoUPLC
import SwiftHandlesAPI
import SwiftKoios
import Testing

@testable import SwiftCardanoChain

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - transaction(hash:) binds more than the body

@Suite("transaction(hash:) checks what the bytes can prove")
struct TransactionByHashBindingTests {
    static let address = try! Address(from: .string(
        "addr1q9d34spgg2kdy47n82e7x9pdd6vql6d2engxmpj20jmhuc2047yqd4xnh7u6u5jp4t0q3fkxzckph4tgnzvamlu7k5psuahzcp"))

    static func body(committingTo auxiliaryData: AuxiliaryData?) throws -> TransactionBody {
        let input = TransactionInput(transactionId: TransactionId(payload: Data(repeating: 1, count: 32)), index: 0)
        return TransactionBody(
            inputs: .list([input]),
            outputs: [TransactionOutput(address: address, amount: Value(coin: 8_000_000))],
            fee: 2_000_000,
            auxiliaryDataHash: try auxiliaryData?.hash()
        )
    }

    static func metadata(_ value: Int) throws -> AuxiliaryData {
        try AuxiliaryData(data: .metadata(Metadata([674: .int(value)])))
    }

    /// Serves `transaction`'s bytes for the id of `body`.
    static func lookUp(_ transaction: Transaction, as body: TransactionBody) async throws -> Transaction {
        let context = ServingChainContext(cbor: try transaction.toCBORData())
        return try await context.transaction(hash: try #require(Transaction(
            transactionBody: body, transactionWitnessSet: TransactionWitnessSet()).id))
    }

    @Test("Auxiliary data the body commits to is accepted")
    func committedMetadataAccepted() async throws {
        let aux = try Self.metadata(1)
        let body = try Self.body(committingTo: aux)
        let transaction = Transaction(
            transactionBody: body, transactionWitnessSet: TransactionWitnessSet(), auxiliaryData: aux)
        let found = try await Self.lookUp(transaction, as: body)
        #expect(try found.auxiliaryDataHash() == body.auxiliaryDataHash)
    }

    @Test("Swapped auxiliary data is refused")
    func swappedMetadataRefused() async throws {
        let body = try Self.body(committingTo: try Self.metadata(1))
        let forged = Transaction(
            transactionBody: body, transactionWitnessSet: TransactionWitnessSet(),
            auxiliaryData: try Self.metadata(2))
        await #expect(throws: CardanoChainError.self) {
            _ = try await Self.lookUp(forged, as: body)
        }
    }

    @Test("Removed auxiliary data is refused")
    func removedMetadataRefused() async throws {
        let body = try Self.body(committingTo: try Self.metadata(1))
        let forged = Transaction(transactionBody: body, transactionWitnessSet: TransactionWitnessSet())
        await #expect(throws: CardanoChainError.self) {
            _ = try await Self.lookUp(forged, as: body)
        }
    }

    @Test("Auxiliary data added to a body that commits to none is refused")
    func addedMetadataRefused() async throws {
        let body = try Self.body(committingTo: nil)
        let forged = Transaction(
            transactionBody: body, transactionWitnessSet: TransactionWitnessSet(),
            auxiliaryData: try Self.metadata(1))
        await #expect(throws: CardanoChainError.self) {
            _ = try await Self.lookUp(forged, as: body)
        }
    }

    @Test("A vkey witness that signs the id is accepted; a forged one is refused")
    func vkeyWitnessesChecked() async throws {
        let body = try Self.body(committingTo: nil)
        let keys = try PaymentKeyPair.generate()
        let signature = try keys.signingKey.sign(data: body.hash())
        let witness = VerificationKeyWitness(vkey: .verificationKey(keys.verificationKey), signature: signature)
        let signed = Transaction(
            transactionBody: body,
            transactionWitnessSet: TransactionWitnessSet(vkeyWitnesses: .list([witness])))
        let found = try await Self.lookUp(signed, as: body)
        #expect(found.transactionWitnessSet.vkeyWitnesses?.asList.count == 1)

        var tampered = signature
        tampered[0] ^= 0xFF
        let forgedWitness = VerificationKeyWitness(vkey: .verificationKey(keys.verificationKey), signature: tampered)
        let forged = Transaction(
            transactionBody: body,
            transactionWitnessSet: TransactionWitnessSet(vkeyWitnesses: .list([forgedWitness])))
        await #expect(throws: CardanoChainError.self) {
            _ = try await Self.lookUp(forged, as: body)
        }
    }

    @Test("The on-chain fixture still passes every check")
    func onChainFixturePasses() async throws {
        let id = try TransactionId(from: .string(ChainFixtures.mapRedeemerTransactionId))
        let context = ServingChainContext(cbor: Data(hex: try ChainFixtures.mapRedeemerTransactionHex()))
        let transaction = try await context.transaction(hash: id)
        #expect(transaction.id == id)
    }
}

// MARK: - Local evaluation fails closed

@Suite("Local evaluation throws on a failed redeemer")
struct LocalEvaluationFailureTests {
    @Test("A failing script throws transactionFailed naming its redeemer")
    func failingScriptThrows() async throws {
        var parser = UPLCParser()
        let program = try DeBruijnConverter().convert(try parser.parse("(program 1.1.0 (lam ctx (error)))"))
        let script = PlutusV3Script(data: try Primitive.bytes(try FlatEncoder().encode(program)).toCBORData())
        let policy = try scriptHash(script: .plutusV3Script(script))

        let address = TransactionByHashBindingTests.address
        let input = TransactionInput(transactionId: TransactionId(payload: Data(repeating: 1, count: 32)), index: 0)
        let spent = UTxO(input: input, output: TransactionOutput(address: address, amount: Value(coin: 10_000_000)))
        let minted = MultiAsset([policy: Asset([AssetName(from: "T"): BigInt(1)])])
        let body = TransactionBody(
            inputs: .list([input]),
            outputs: [TransactionOutput(address: address, amount: Value(coin: 8_000_000, multiAsset: minted))],
            fee: 2_000_000,
            mint: minted,
            collateral: .list([input])
        )
        let redeemer = Redeemer(
            tag: .mint, index: 0, data: try Unit().toPlutusData(),
            exUnits: ExecutionUnits(mem: 14_000_000, steps: 10_000_000_000))
        let tx = Transaction(
            transactionBody: body,
            transactionWitnessSet: TransactionWitnessSet(redeemers: .list([redeemer]), plutusV3Script: .list([script])))

        let context = try await BlockFrostChainContext(
            projectId: "fake-project-id",
            network: .mainnet,
            client: SwiftBlockfrostAPI.Client(
                serverURL: URL(string: "https://cardano-mainnet.blockfrost.io/api/v0")!,
                transport: MockTransport()
            )
        )
        let parameters = try await context.protocolParameters()
        let error = await #expect(throws: CardanoChainError.self) {
            _ = try await context.evaluateTx(tx: tx, resolvedInputs: [spent], protocolParameters: parameters)
        }
        guard case .transactionFailed(let message) = error else {
            Issue.record("Expected transactionFailed, got \(String(describing: error))")
            return
        }
        #expect(message?.contains("mint:0") == true)
    }
}

// MARK: - stakePoolInfo(poolId:strict:) default

@Suite("The default strict stake-pool lookup fails closed")
struct StrictStakePoolDefaultTests {
    @Test("strict: true throws notImplemented instead of returning unverified metadata")
    func strictThrowsNotImplemented() async throws {
        let context = ServingChainContext(cbor: Data())
        let error = await #expect(throws: CardanoChainError.self) {
            _ = try await context.stakePoolInfo(poolId: "pool1", strict: true)
        }
        guard case .notImplemented = error else {
            Issue.record("Expected notImplemented, got \(String(describing: error))")
            return
        }
        #expect(await context.oneArgumentCalls == 0)
    }

    @Test("strict: false still uses the single-argument lookup")
    func lenientUsesSingleArgument() async throws {
        let context = ServingChainContext(cbor: Data())
        let error = await #expect(throws: CardanoChainError.self) {
            _ = try await context.stakePoolInfo(poolId: "pool1", strict: false)
        }
        guard case .valueError(let message) = error else {
            Issue.record("Expected the single-argument overload's error, got \(String(describing: error))")
            return
        }
        #expect(message == ServingChainContext.oneArgumentMessage)
        #expect(await context.oneArgumentCalls == 1)
    }
}

// MARK: - Helpers

/// A transport that answers every request with the same JSON body.
private struct FixedJSONTransport: ClientTransport {
    let body: String

    func send(
        _ request: HTTPTypes.HTTPRequest,
        body: OpenAPIRuntime.HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPTypes.HTTPResponse, OpenAPIRuntime.HTTPBody?) {
        (
            HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]),
            .init(Data(self.body.utf8))
        )
    }
}

/// A context that serves fixed transaction bytes and relies on every other default.
private actor ServingChainContext: ChainContext {
    static let oneArgumentMessage = "single-argument stakePoolInfo"

    nonisolated let name = "Serving"
    nonisolated let type: ContextType = .online
    nonisolated let networkId: NetworkId = .mainnet
    nonisolated let cbor: Data
    var oneArgumentCalls = 0

    init(cbor: Data) { self.cbor = cbor }

    func protocolParameters() async throws -> ProtocolParameters {
        throw CardanoChainError.notImplemented("protocolParameters")
    }

    func genesisParameters() async throws -> GenesisParameters {
        throw CardanoChainError.notImplemented("genesisParameters")
    }

    func epoch() async throws -> Int { 0 }

    func era() async throws -> Era? { .conway }

    func lastBlockSlot() async throws -> Int { 0 }

    func transactionCBOR(hash: TransactionId) async throws -> Data { cbor }

    func stakePoolInfo(poolId: String) async throws -> StakePoolInfo {
        oneArgumentCalls += 1
        throw CardanoChainError.valueError(Self.oneArgumentMessage)
    }
}
