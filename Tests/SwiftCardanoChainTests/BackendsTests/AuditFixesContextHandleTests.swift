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

// MARK: - Sub and virtual handles are bound to the requested handle

@Suite("Sub and virtual handle answers are bound to the handle asked for")
struct SubHandleBindingTests {
    static let address =
        "addr1qyeaulx8ghvlvhje4n7jaq0n3y9gqkyjenlaw950p4v0yrdz7kedjgqglu583zsc4r2mcantxfk0vt62x6vmm2vyskdsqntqw2"

    @Test("CIP-68 and virtual answers that encode the handle are accepted")
    func matchingAnswers() throws {
        // Live Handles API values: `_@lol` (NFT sub-handle) and `0@1.11` (virtual).
        #expect(try subHandleAssetKind(handle: "_@lol", name: "_@lol", hex: "000de1405f406c6f6c")
            == .cip68("000de1405f406c6f6c"))
        #expect(try subHandleAssetKind(handle: "0@1.11", name: "0@1.11", hex: "000000003040312E3131")
            == .virtual("000000003040312e3131"))
    }

    @Test("An answer for another handle is refused", arguments: [
        // A different name, with an asset that matches that name.
        ("eve@bob", "000de140" + convertAssetNameToHex("eve@bob")),
        // The right name, with another handle's asset.
        ("alice@bob", "000de140" + convertAssetNameToHex("eve@bob")),
        ("alice@bob", "00000000" + convertAssetNameToHex("eve@bob")),
        // A prefix with nothing after it, which the old prefix check accepted.
        ("alice@bob", "000de140"),
    ])
    func mismatchedAnswers(name: String, hex: String) {
        #expect(throws: AdaHandleError.self) {
            _ = try subHandleAssetKind(handle: "alice@bob", name: name, hex: hex)
        }
    }

    @Test("resolveSubOrVirtualHandle refuses a substituted asset before asking Koios")
    func resolverRefusesSubstitution() async throws {
        let body = """
        {"name": "alice@bob", "hex": "000de140\(convertAssetNameToHex("eve@bob"))",
         "resolved_addresses": {"ada": "\(Self.address)"}}
        """
        let handles = try Handles(
            network: .mainnet,
            apiKey: "test",
            client: SwiftHandlesAPI.Client(
                serverURL: URL(string: "https://api.handle.me")!,
                transport: FixedJSONTransport(body: body)
            )
        )
        let koios = try Koios(
            network: .mainnet,
            apiKey: "test",
            client: SwiftKoios.Client(
                serverURL: URL(string: "https://api.koios.rest/api/v1")!,
                transport: KoiosMockTransport()
            )
        )
        let error = await #expect(throws: AdaHandleError.self) {
            _ = try await resolveSubOrVirtualHandle(
                handle: "alice@bob", policyId: try getPolicyId(for: .mainnet),
                network: .mainnet, koios: koios, handles: handles)
        }
        guard case .adahandleAPIError = error else {
            Issue.record("Expected adahandleAPIError, got \(String(describing: error))")
            return
        }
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
