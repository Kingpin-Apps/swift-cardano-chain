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
/// Iagon needs `IAGON_API_KEY`, which serves mainnet and preview alike. Nexus needs `NEXUS_API_KEY` (mainnet) and
/// `NEXUS_API_KEY_PREPROD`; each network's tests run only when its key is set.
enum ProviderLive {
    static let environment = ProcessInfo.processInfo.environment

    static func on(_ flag: String, _ key: String) -> Bool {
        environment[flag] == "1" && !(environment[key] ?? "").isEmpty
    }

    static let iagon = on("IAGON_LIVE_TESTS", "IAGON_API_KEY")
    static let nexusMainnet = on("NEXUS_LIVE_TESTS", "NEXUS_API_KEY")
    static let nexusPreprod = on("NEXUS_LIVE_TESTS", "NEXUS_API_KEY_PREPROD")
    /// Reading every governance action with its votes takes a few hundred requests.
    static let slow = environment["PROVIDER_LIVE_SLOW"] == "1"

    /// A mainnet script address with few outputs.
    static let mainnetAddress = "addr1wxth3mxy0vsh8a5eyjn36e7a9x8vw02rcjeutmqc4yyll2qj38q0l"
    /// A preprod address with a handful of outputs, one from a known transaction.
    static let preprodAddress =
        "addr_test1qzx0k0vpvj49rp6w9chlc54zvf08p692t5lqaddwcsneq8tf3acsk2zc7j053l8ge0snlah0zhhppkv940cx6zlucm0qt9wpy9"
    static let preprodTx = "c079a664e1a82176391a1a6480bfc0c6c2ef0617c0af00f3938335e57f4932e1"
    /// A preview wallet that holds test ada.
    static let previewAddress =
        "addr_test1qr8frtqv805mpvnpq0pqunpk4jqgapp5rp9slj899n7tkwvvf509ychrk8j0tjsazxgpmq8ytaz63nyt7qjlp3mrcn3sk7a5tm"
    /// A preprod DRep with voting power.
    static let preprodDRep = "drep1ygzlzlzj8r9c3zutlgh9ugqx958cwr6q704xtt9j5uf4lzsz9rwhm"
    /// Mainnet governance actions that have concluded, so their answers no longer change.
    static let hardFork = "fdd468da5cc4ac8431dcd7e2b3211666c73bc229f85879469f67f1d9d51d344d" // enacted, epochs 637–644
    static let updateCommittee = "729daaf2f9f89f842a61f6e3ebf7e57d16d6fa4116e29c13114780cb39090850" // enacted
    static let treasuryWithdrawal = "72491608dc1a500d38613214069a2bd3b7e9a0e670d5abd7d6374e6bb54fc0e8" // expired

    /// A preprod treasury withdrawal whose votes Nexus answers only with 503 or 504.
    static let nexusVotesOutage = "0e6f88b31c0b746bc7768d97cf2f27660602ad471a3f3e861ec122643989ce3d"

    static func action(_ hash: String, _ index: UInt16 = 0) throws -> GovActionID {
        GovActionID(transactionID: try TransactionId(from: .string(hash)), govActionIndex: index)
    }

    /// A mainnet PlutusV2 script.
    static let mainnetScript = "ea07b733d932129c378af627436e7cbc2ef0bf96e0036bb51b3bde6b"
}

@Suite("Provider live tests", .serialized)
struct ProviderLiveTests {
    /// The checks every context must pass: genesis, tip, epoch, parameters, UTxOs.
    private func readChain(
        _ context: some ChainContext, magic: Int, address: String, securityParam: UInt64 = 2160
    ) async throws -> ProtocolParameters {
        let genesis = try await context.genesisParameters()
        #expect(genesis.networkMagic.map(Int.init) == magic)
        #expect((genesis.epochLength ?? 0) > 0)
        #expect(genesis.securityParam == securityParam)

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

        let script = try await context.plutusScript(hash: ProviderLive.mainnetScript)
        guard case .plutusV2Script = script else {
            Issue.record("expected a PlutusV2 script, got \(script)")
            return
        }
        #expect(try await context.treasury() > 0)
        _ = try await context.openGovActions()
    }

    @Test("Iagon Insight preview", .enabled(if: ProviderLive.iagon))
    func iagonPreview() async throws {
        let context = try await IagonInsightChainContext(network: .preview)
        #expect(context.networkId == .testnet)
        // Preview settles faster than mainnet and preprod: k is 432, not 2160.
        _ = try await readChain(context, magic: 2, address: ProviderLive.previewAddress, securityParam: 432)

        let address = try Address(from: .string(ProviderLive.previewAddress))
        let utxos = try await context.utxos(address: address)
        #expect(!utxos.isEmpty, "the preview wallet should hold test ada")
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

    @Test("Nexus mainnet governance", .enabled(if: ProviderLive.nexusMainnet))
    func nexusGovernance() async throws {
        let context = try await NexusChainContext(network: .mainnet)

        let hardFork = try await context.govActionInfo(govActionID: try ProviderLive.action(ProviderLive.hardFork))
        guard case .hardForkInitiationAction = hardFork.govAction else {
            Issue.record("expected a hard fork, got \(String(describing: hardFork.govAction))")
            return
        }
        #expect(hardFork.status == .enacted)
        #expect(hardFork.proposedIn == 637)
        #expect(hardFork.expiresAfter == 644)

        let committee = try await context.govActionVotes(govActionID: try ProviderLive.action(ProviderLive.updateCommittee))
        guard case .updateCommittee = committee.govAction else {
            Issue.record("expected a committee update, got \(committee.govAction)")
            return
        }
        #expect(committee.status == .enacted)
        #expect(committee.deposit == 100_000_000_000)
        #expect(!committee.dRepVotes.isEmpty)
        #expect(!committee.stakePoolVotes.isEmpty)

        let withdrawal = try await context.govActionVotes(
            govActionID: try ProviderLive.action(ProviderLive.treasuryWithdrawal))
        #expect(withdrawal.status == .expired)
        #expect(!withdrawal.committeeVotes.isEmpty)

        let state = try await context.committeeState()
        #expect(!state.members.isEmpty)
        #expect(state.threshold != nil)
        let first = try #require(state.members.first)
        let byCold = try await context.committeeMemberInfo(cold: first.coldCredential)
        #expect(byCold.expiration == first.expiration)

        // A committee vote's hot key finds its member while it is still the
        // member's current key; at least one of the action's voters should be.
        var found = 0
        for vote in withdrawal.committeeVotes {
            if let member = try? await context.committeeMemberInfo(hot: vote.credential) {
                #expect(member.hotCredential == vote.credential)
                found += 1
            }
        }
        #expect(found > 0)

        let unknown = try ProviderLive.action(String(repeating: "0", count: 64))
        await #expect(throws: CardanoChainError.self) { _ = try await context.govActionInfo(govActionID: unknown) }
    }

    @Test("Nexus preprod stake distributions", .enabled(if: ProviderLive.nexusPreprod))
    func nexusDistributions() async throws {
        let context = try await NexusChainContext(network: .preprod)
        let dreps = try await context.drepStakeDistribution()
        #expect(dreps.count > 100)
        #expect(Set(dreps.map { try! $0.drep.id((.bech32, .cip129)) }).count == dreps.count)
        let pools = try await context.spoStakeDistribution()
        #expect(pools.count > 10)
        #expect(pools.allSatisfy { $0.stake > 0 })
    }

    @Test(
        "Iagon and Nexus agree on a governance action",
        .enabled(if: ProviderLive.iagon && ProviderLive.nexusMainnet))
    func agreeOnAction() async throws {
        let id = try ProviderLive.action(ProviderLive.hardFork)
        let iagon = try await IagonInsightChainContext(network: .mainnet).govActionInfo(govActionID: id)
        let nexus = try await NexusChainContext(network: .mainnet).govActionInfo(govActionID: id)
        #expect(iagon.govAction == nexus.govAction)
        #expect(iagon.expiresAfter == nexus.expiresAfter)
        #expect(iagon.status == .enacted)
        #expect(iagon.enactedEpoch != nil)
    }

    @Test("Nexus preprod: every governance action", .enabled(if: ProviderLive.nexusPreprod && ProviderLive.slow))
    func nexusAllActions() async throws {
        let context = try await NexusChainContext(network: .preprod)
        // Since 2026-12-08 Nexus answers 503 or 504 for this one action's votes, at any
        // page size, so govActionsAll() throws rather than return the action without its
        // votes. When Nexus serves them again this known issue stops matching and the
        // test reports it, so the marker can be removed.
        try await withKnownIssue("Nexus cannot serve the votes of preprod action \(ProviderLive.nexusVotesOutage)#0") {
            let all = try await context.govActionsAll()
            #expect(all.count > 100)
            #expect(Set(all.map { try! $0.govActionId.id() }).count == all.count)
        } matching: { issue in
            guard let error = issue.error else { return false }
            let text = String(describing: error)
            return text.contains(ProviderLive.nexusVotesOutage) && (text.contains("504") || text.contains("503"))
        }
    }
}
