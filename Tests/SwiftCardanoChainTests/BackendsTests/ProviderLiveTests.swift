import Foundation
import SwiftCardanoCore
import Testing

@testable import SwiftCardanoChain

/// Opt-in tests against the real Iagon Insight and Nexus APIs. They only read
/// the chain; nothing is submitted.
///
/// ```sh
/// IAGON_LIVE_TESTS=1 NEXUS_LIVE_TESTS=1 \
///   op run --env-file ~/.secrets.env -- swift test --filter ProviderLiveTests
/// ```
///
/// Iagon needs `IAGON_API_KEY`. Nexus needs `NEXUS_API_KEY` (mainnet) and
/// `NEXUS_API_KEY_PREPROD`; each network's tests run only when its key is set.
enum ProviderLive {
    static let environment = ProcessInfo.processInfo.environment

    static func on(_ flag: String, _ key: String) -> Bool {
        environment[flag] == "1" && !(environment[key] ?? "").isEmpty
    }

    static let iagon = on("IAGON_LIVE_TESTS", "IAGON_API_KEY")
    static let nexusMainnet = on("NEXUS_LIVE_TESTS", "NEXUS_API_KEY")
    static let nexusPreprod = on("NEXUS_LIVE_TESTS", "NEXUS_API_KEY_PREPROD")

    /// A mainnet script address with few outputs.
    static let mainnetAddress = "addr1wxth3mxy0vsh8a5eyjn36e7a9x8vw02rcjeutmqc4yyll2qj38q0l"
    /// A preprod address with a handful of outputs, one from a known transaction.
    static let preprodAddress =
        "addr_test1qzx0k0vpvj49rp6w9chlc54zvf08p692t5lqaddwcsneq8tf3acsk2zc7j053l8ge0snlah0zhhppkv940cx6zlucm0qt9wpy9"
    static let preprodTx = "c079a664e1a82176391a1a6480bfc0c6c2ef0617c0af00f3938335e57f4932e1"
    /// A preprod DRep with voting power.
    static let preprodDRep = "drep1ygzlzlzj8r9c3zutlgh9ugqx958cwr6q704xtt9j5uf4lzsz9rwhm"
    /// A mainnet PlutusV2 script.
    static let mainnetScript = "ea07b733d932129c378af627436e7cbc2ef0bf96e0036bb51b3bde6b"
}

@Suite("Provider live tests", .serialized)
struct ProviderLiveTests {
    /// The checks every context must pass: genesis, tip, epoch, parameters, UTxOs.
    private func readChain(
        _ context: some ChainContext, magic: Int, address: String
    ) async throws -> ProtocolParameters {
        let genesis = try await context.genesisParameters()
        #expect(genesis.networkMagic.map(Int.init) == magic)
        #expect((genesis.epochLength ?? 0) > 0)
        #expect(genesis.securityParam == 2160 as UInt64?)

        let epoch = try await context.epoch()
        let tip = try await context.chainTip()
        #expect(epoch > 0)
        #expect(tip.epoch.map(Int.init) == epoch)
        #expect(try await context.lastBlockSlot() > 0)

        let parameters = try await context.protocolParameters()
        #expect(parameters.protocolVersion.major >= 10)
        #expect(parameters.costModels.PlutusV1.count >= 166)
        #expect(parameters.costModels.PlutusV3.count >= 251)
        #expect(parameters.txFeePerByte > 0)
        #expect(try await context.era() == .conway)

        let utxos = try await context.utxos(address: try Address(from: .string(address)))
        for utxo in utxos {
            #expect(try utxo.output.address.toBech32() == address)
            #expect(utxo.output.amount.coin > 0)
        }
        return parameters
    }

    @Test("Iagon Insight mainnet", .enabled(if: ProviderLive.iagon))
    func iagonMainnet() async throws {
        let context = try await IagonInsightChainContext(network: .mainnet)
        _ = try await readChain(context, magic: 764_824_073, address: ProviderLive.mainnetAddress)

        let script = try await context.script(hash: ProviderLive.mainnetScript)
        guard case .plutusV2Script = script else {
            Issue.record("expected a PlutusV2 script, got \(script)")
            return
        }
        #expect(try await context.treasury() > 0)
        _ = try await context.openGovActions()
    }

    @Test("Nexus mainnet", .enabled(if: ProviderLive.nexusMainnet))
    func nexusMainnet() async throws {
        let context = try await NexusChainContext(network: .mainnet)
        _ = try await readChain(context, magic: 764_824_073, address: ProviderLive.mainnetAddress)
        let script = try await context.script(hash: ProviderLive.mainnetScript)
        guard case .plutusV2Script = script else {
            Issue.record("expected a PlutusV2 script, got \(script)")
            return
        }
    }

    @Test("Nexus preprod", .enabled(if: ProviderLive.nexusPreprod))
    func nexusPreprod() async throws {
        let context = try await NexusChainContext(network: .preprod)
        _ = try await readChain(context, magic: 1, address: ProviderLive.preprodAddress)

        let input = TransactionInput(transactionId: try TransactionId(from: .string(ProviderLive.preprodTx)), index: 0)
        let found = try #require(try await context.utxo(input: input))
        #expect(try found.0.output.address.toBech32() == ProviderLive.preprodAddress)
        let cbor = try await context.transactionCBOR(hash: input.transactionId)
        #expect(!cbor.isEmpty)

        let pools = try await context.stakePools()
        #expect(!pools.isEmpty)
        _ = try await context.openGovActions()

        let registered = try await context.drepInfo(drep: try DRep(from: ProviderLive.preprodDRep))
        #expect(registered.status == .registered)
        #expect(registered.stake > 0)
        let unknown = DRep(credential: .verificationKeyHash(VerificationKeyHash(payload: Data(repeating: 0x5a, count: 28))))
        #expect(try await context.drepInfo(drep: unknown).status == .notRegistered)
    }

    @Test("A Nexus key for one network refuses another", .enabled(if: ProviderLive.nexusPreprod))
    func nexusNetworkMismatch() async throws {
        let preprodKey = try #require(ProviderLive.environment["NEXUS_API_KEY_PREPROD"])
        let context = try await NexusChainContext(apiKey: preprodKey, network: .mainnet)
        await #expect(throws: CardanoChainError.self) { _ = try await context.epoch() }
    }

    @Test(
        "Iagon and Nexus agree on mainnet's protocol parameters",
        .enabled(if: ProviderLive.iagon && ProviderLive.nexusMainnet))
    func agree() async throws {
        let iagon = try await IagonInsightChainContext(network: .mainnet).queryProtocolParameters()
        let nexus = try await NexusChainContext(network: .mainnet).queryProtocolParameters()
        // Equal cost-model lists confirm both send them in ledger order.
        #expect(iagon.costModels.PlutusV1 == nexus.costModels.PlutusV1)
        #expect(iagon.costModels.PlutusV2 == nexus.costModels.PlutusV2)
        #expect(iagon.costModels.PlutusV3 == nexus.costModels.PlutusV3)
        #expect(iagon.executionUnitPrices.priceMemory == nexus.executionUnitPrices.priceMemory)
        #expect(iagon.executionUnitPrices.priceSteps == nexus.executionUnitPrices.priceSteps)
        #expect(iagon.minFeeRefScriptCostPerByte == nexus.minFeeRefScriptCostPerByte)
        #expect(iagon.utxoCostPerByte == nexus.utxoCostPerByte)
        #expect(iagon.maxTxExecutionUnits.memory == nexus.maxTxExecutionUnits.memory)
        #expect(iagon.dRepVotingThresholds.ppGovGroup == nexus.dRepVotingThresholds.ppGovGroup)
    }
}
