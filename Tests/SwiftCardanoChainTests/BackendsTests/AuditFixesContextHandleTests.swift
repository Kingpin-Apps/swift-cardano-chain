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
