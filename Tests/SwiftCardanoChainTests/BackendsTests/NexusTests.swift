import Foundation
import OpenAPIRuntime
import SwiftCardanoCore
import SwiftNexusAPI
import Testing

@testable import SwiftCardanoChain

/// Nexus responses, trimmed from live preprod answers.
private enum NexusFixture {
    static let address =
        "addr_test1qzx0k0vpvj49rp6w9chlc54zvf08p692t5lqaddwcsneq8tf3acsk2zc7j053l8ge0snlah0zhhppkv940cx6zlucm0qt9wpy9"
    static let txHash = "c079a664e1a82176391a1a6480bfc0c6c2ef0617c0af00f3938335e57f4932e1"
    static let spentTx = "b8b97ec99e37885f301fb34cd2bf3a04f31f7b603272f59bdae9ac1944467fad"
    static let cborHex =
        "82825820c079a664e1a82176391a1a6480bfc0c6c2ef0617c0af00f3938335e57f4932e100825839008cfb3d8164aa51874e2e2ffc52a2625e70e8aa5d3e0eb5aec427901d698f710b2858f49f48fce8cbe13ff6ef15ee10d985abf06d0bfcc6de1a7732d3c3"
    static let stake = "stake_test1up5c7ugt9pv0f86gln5vhcfl7mh3tmssmxz6hurdp07vdhsqxwk0l"
    static let pool = "pool10208t5hc4l4gll3d64d2a8mml5tjgg9k0nsjvxplt046k7pwkvc"
    static let drep = "drep1ygzlzlzj8r9c3zutlgh9ugqx958cwr6q704xtt9j5uf4lzsz9rwhm"

    static let networkInfo = MockRoute.json("""
        {"networkMagic":1,"systemStart":1654041600,"epochLength":432000,"slotLength":1.0,
         "slotsPerKesPeriod":129600,"maxKesEvolutions":62,"securityParam":2160,
         "activeSlotsCoefficient":0.05,"updateQuorum":5,"maxLovelaceSupply":"45000000000000000"}
        """)
    static let epoch = MockRoute.json(#"{"epoch":330,"startTime":1796256000,"endTime":1796688000}"#)
    static let block = MockRoute.json("""
        {"time":1796689860,"height":5502982,"number":5502982,
         "hash":"23378951e2e3a75f3bf18d0fe3c759cf53d6e88a248d45d54c2b3c96a521468a",
         "slot":141006660,"epoch":330,"era":"7","epoch_slot":88260}
        """)
    static let utxos = MockRoute.json("""
        [{"txHash":"\(txHash)","txIndex":0,"address":"\(address)","value":"1999819715",
          "assets":[],"spent":false,"cborHex":"\(cborHex)"}]
        """)
    static let utxosByInput = MockRoute.json("""
        [{"tx_hash":"\(txHash)","output_index":0,"owner_addr":"\(address)",
          "amounts":[{"unit":"lovelace","quantity":"1999819715"},
                     {"unit":"a0028f350aaabe0545fdcb56b039bfb08e4bb4d8c4d7c3c7d481c235484f534b59","quantity":"42"}],
          "inline_datum":"d87980","spent":false},
         {"tx_hash":"\(spentTx)","output_index":0,"owner_addr":"\(address)",
          "amounts":[{"unit":"lovelace","quantity":"3000000000"}],"spent":true,"consumed_by_tx":"\(txHash)"}]
        """)
    static let account = MockRoute.json("""
        {"active":true,"registered":true,"activeEpoch":329,"controlledAmount":"2997458925",
         "withdrawableAmount":"1234567","poolId":"\(pool)","drepId":null,"stakeAddress":"\(stake)"}
        """)
    static let pools = MockRoute.json("""
        [{"poolIdBech32":"\(pool)","poolStatus":"registered"},
         {"poolIdBech32":"pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy","poolStatus":"retired"}]
        """)
    static let poolDetail = MockRoute.json("""
        {"poolIdBech32":"\(pool)","poolIdHex":"7a9e75d2f8afea8ffe2dd55aae9f7bfd172420b67ce126183f5bebab",
         "poolStatus":"UPDATE","activeEpochNo":46,"marginPct":0.75,"fixedCost":340000000,
         "pledgeDeclared":29950000000,"rewardAddr":"stake_test1upw8urwa89h677fdp8dwcu5lsdc0jf0m5gsjf4qvdu09ehqycx365",
         "owners":["stake_test1urecmm5ryx2depyp78fag2xtga2qwdvjax2f7jsznux73kqyqpk9r"],
         "relays":[{"ipv4":null,"ipv6":null,"dns":"foghorn.lbcrypt.com","port":9505},
                   {"ipv4":"198.51.100.4","ipv6":null,"dns":null,"port":3001}],
         "metaUrl":"https://www.lbcrypt.com/json/LBCT2.json",
         "metaHash":"\\\\xd032d1a8e5d2daed61f5d68e5f9472fde564b18b89d1c7def4d4290fcdfad88c",
         "vrfKeyHash":"d32040ff9a2dc730da9beb39e8d7ee8dae1a8fe06d2735c367b092b5f6c0c0d0",
         "liveStake":1000000,"activeStake":900000}
        """)
    static let drepInfo = MockRoute.json("""
        {"drepId":"\(drep)","status":"ACTIVE","active":true,"votingPower":400697542339535,
         "deposit":500000000,"expiresEpochNo":340,"metaUrl":"https://example.com/drep.jsonld",
         "metaHash":"ff1d057de43f4f58adda2a31db958d3a8caf6982f44175116deb5cfa5b854912"}
        """)
    static let proposals = MockRoute.json("""
        {"items":[
          {"txHash":"\(txHash)","index":0,"type":"INFO_ACTION","status":"LIVE","deposit":1000000000,
           "anchorUrl":"https://hamster-stake-pool.de/black-friday-info-action.json",
           "anchorHash":"ff1d057de43f4f58adda2a31db958d3a8caf6982f44175116deb5cfa5b854912",
           "submittedEpoch":328,"expiresEpoch":335},
          {"txHash":"\(spentTx)","index":0,"type":"PARAMETER_CHANGE_ACTION","status":"EXPIRED",
           "deposit":1000000000,"submittedEpoch":300,"expiresEpoch":307}],
         "page":1,"pageSize":100,"total":2}
        """)
    /// The preprod info action the transaction fixture makes.
    static func proposal(status: String = "LIVE") -> MockRoute {
        .json("""
            {"govActionId":"\(txHash)#0","txHash":"\(txHash)","index":0,"type":"INFO_ACTION","status":"\(status)",
             "deposit":1000000000,"returnAddress":"\(stake)","submittedEpoch":328,"expiresEpoch":335,
             "govAction":{"type":"INFO_ACTION"}}
            """)
    }
    static let ccHot = "646d1b3ac94568a422b687db6c47acdf849f1674982ae4f9a494be43"
    static let drepHash = "05f17c5238cb888b8bfa2e5e2006143f870f40f3ea65acb2a7135f8a"
    /// Newest first, as Nexus lists them; the DRep's own earlier vote is not
    /// in Nexus's list, but a repeat must still keep one vote per voter.
    static let votes = MockRoute.json("""
        {"items":[
          {"voterRole":"DRep","voterHash":"\(drepHash)","drepId":"\(drep)","vote":"No","votedAt":300,"hasScript":false,"voterId":"\(drep)"},
          {"voterRole":"SPO","voterHash":"7a9e75d2f8afea8ffe2dd55aae9f7bfd172420b67ce126183f5bebab","vote":"Abstain","votedAt":200,"hasScript":false,"voterId":"\(pool)"},
          {"voterRole":"ConstitutionalCommittee","voterHash":"\(ccHot)","vote":"Yes","votedAt":150,"hasScript":true,
           "committeeColdHash":"1980dbf1ad624b0cb5410359b5ab14d008561994a6c2b6c53fabec00"},
          {"voterRole":"DRep","voterHash":"\(drepHash)","drepId":"\(drep)","vote":"Yes","votedAt":100,"hasScript":false,"voterId":"\(drep)"}],
         "page":1,"pageSize":100,"total":4}
        """)
    static let committee = MockRoute.json("""
        {"thresholdNumerator":2,"thresholdDenominator":3,"members":[
          {"hash":"1980dbf1ad624b0cb5410359b5ab14d008561994a6c2b6c53fabec00","credType":"SCRIPTHASH",
           "startEpoch":229,"expiredEpoch":372,"hotHashes":["\(ccHot)"]},
          {"hash":"84aebcfd3e00d0f87af918fc4b5e00135f407e379893df7e7d392c6a","credType":"SCRIPTHASH","startEpoch":229,
           "expiredEpoch":372,"hotHashes":["4a8227024748d7ff9d52cb0ed38b715b8c41833ddfd13c0ddca93d76",
                                           "2ea7a78eb914d988b9d368ed88906f3bc9fc5421667dea6a366710ec"]},
          {"hash":"0af99047bc90e0d9073467548a19a85089b766e73eb807748a2ad361","credType":"ADDR_KEYHASH",
           "startEpoch":200,"expiredEpoch":320}]}
        """)
    static let dreps = MockRoute.json("""
        {"items":[
          {"drepId":"\(drep)","drepType":"ADDR_KEYHASH","status":"ACTIVE","votingPower":400697542339535},
          {"drepId":"drep1yg3j4dkpz3j0eh4e9d5l3uy43sf5ndz2wv4c2fywgdcu4wsjmj5wp","drepType":"ADDR_KEYHASH","status":"INACTIVE","votingPower":60605456997549},
          {"drepId":"drep1ygucyyfvzezxu5993n0ls25tfp5f5lvfxavmcl3s58jwsmgkgwmfz","drepType":"ADDR_KEYHASH","status":"RETIRED","votingPower":0}],
         "page":1,"pageSize":100,"total":3}
        """)
    static let evaluation = MockRoute.json("""
        [{"redeemerTag":"SPEND","index":0,"exUnits":{"mem":1700,"steps":476468}},
         {"redeemerTag":"MINT","index":1,"exUnits":{"mem":20,"steps":30}}]
        """)

    static var all: [String: MockRoute] {
        [
            SwiftNexusAPI.Operations.GetNetworkInfo.id: networkInfo,
            SwiftNexusAPI.Operations.GetLatestEpoch.id: epoch,
            SwiftNexusAPI.Operations.GetLatestEpochParameters.id: .file("nexus/parameters"),
            SwiftNexusAPI.Operations.GetLatestBlock.id: block,
            SwiftNexusAPI.Operations.GetUtxosByAddress.id: utxos,
            SwiftNexusAPI.Operations.GetUtxos.id: utxosByInput,
            SwiftNexusAPI.Operations.GetAccountInformation.id: account,
            SwiftNexusAPI.Operations.GetPools.id: pools,
            SwiftNexusAPI.Operations.GetPoolInformation.id: poolDetail,
            SwiftNexusAPI.Operations.GetGovernanceDRep.id: drepInfo,
            SwiftNexusAPI.Operations.GetProposals.id: proposals,
            SwiftNexusAPI.Operations.EvaluateTransaction.id: evaluation,
            SwiftNexusAPI.Operations.TransactionsCbor.id: .file("nexus/transaction-cbor"),
            SwiftNexusAPI.Operations.SubmitTransaction.id: .json("\"\(txHash)\""),
            SwiftNexusAPI.Operations.GetProposal.id: proposal(),
            SwiftNexusAPI.Operations.GetProposalVotes.id: votes,
            SwiftNexusAPI.Operations.GetCommittee.id: committee,
            SwiftNexusAPI.Operations.SearchGovernanceDReps.id: dreps,
        ]
    }

    static func transactionCBOR() throws -> Data {
        let url = Bundle.module.url(forResource: "nexus/transaction-cbor", withExtension: "json", subdirectory: "data")!
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return Data(hex: object["cbor"] as! String)!
    }
}

private extension Data {
    init?(hex: String) {
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }
}

@Suite("Nexus chain context")
struct NexusTests {
    private func context(
        _ overrides: [String: MockRoute] = [:], network: SwiftCardanoCore.Network = .preprod
    ) async throws -> (NexusChainContext, RequestLog) {
        let transport = MockRouteTransport(routes: NexusFixture.all.merging(overrides) { $1 })
        let client = SwiftNexusAPI.Client(
            serverURL: URL(string: try NexusChainContext.baseURL(for: network))!, transport: transport)
        let context = try await NexusChainContext(
            apiKey: "nxs_fake", network: network, environmentVariable: nil, client: client)
        return (context, transport.log)
    }

    @Test("One host for every network, and only Cardano's three")
    func urls() async throws {
        for network: SwiftCardanoCore.Network in [.mainnet, .preprod, .preview] {
            #expect(try NexusChainContext.baseURL(for: network) == "https://nexus.gerowallet.io")
        }
        #expect(throws: CardanoChainError.self) { _ = try NexusChainContext.baseURL(for: .guildnet) }
    }

    @Test("A missing key throws before any request")
    func missingKey() async {
        await #expect(throws: CardanoChainError.self) {
            _ = try await NexusChainContext(
                apiKey: "", network: .preview, environmentVariable: "SWIFT_CARDANO_CHAIN_TEST_UNSET")
        }
    }

    @Test("Each network reads its own key variable by default")
    func keyVariables() {
        #expect(SwiftNexusAPI.Network.mainnet.defaultEnvironmentVariable == "NEXUS_API_KEY")
        #expect(SwiftNexusAPI.Network.preprod.defaultEnvironmentVariable == "NEXUS_API_KEY_PREPROD")
        #expect(SwiftNexusAPI.Network.preview.defaultEnvironmentVariable == "NEXUS_API_KEY_PREVIEW")
    }

    @Test("Name, type and network; every request names the network")
    func identity() async throws {
        let (preprod, log) = try await context()
        let (mainnet, mainLog) = try await context(network: .mainnet)
        #expect(preprod.name == "Nexus")
        #expect(preprod.type == .online)
        #expect(preprod.networkId == .testnet)
        #expect(mainnet.networkId == .mainnet)
        _ = try await preprod.epoch()
        _ = try await mainnet.epoch()
        #expect(log.first(SwiftNexusAPI.Operations.GetLatestEpoch.id)?.query("network") == "CARDANO_PREPROD")
        #expect(mainLog.first(SwiftNexusAPI.Operations.GetLatestEpoch.id)?.query("network") == "CARDANO_MAINNET")
    }

    @Test("Genesis parameters, epoch and tip")
    func chainState() async throws {
        let (context, _) = try await context()
        let genesis = try await context.genesisParameters()
        #expect(genesis.networkMagic == 1)
        #expect(genesis.systemStart == Date(timeIntervalSince1970: 1_654_041_600))
        #expect(genesis.slotLength == 1)
        #expect(genesis.activeSlotsCoefficient == unit(1, 20))
        #expect(genesis.maxLovelaceSupply == 45_000_000_000_000_000)
        #expect(try await context.epoch() == 330)
        #expect(try await context.lastBlockSlot() == 141_006_660)
        let tip = try await context.chainTip()
        #expect(tip.block == 5_502_982)
        #expect(tip.slotInEpoch == 88_260)
    }

    @Test("Protocol parameters are exact, with ledger-ordered cost models")
    func protocolParameters() async throws {
        let (context, _) = try await context()
        let p = try await context.protocolParameters()
        #expect(p.executionUnitPrices.priceMemory == nonNegative(577, 10_000))
        #expect(p.executionUnitPrices.priceSteps == nonNegative(721, 10_000_000))
        #expect(p.monetaryExpansion == unit(3, 1000))
        #expect(p.poolPledgeInfluence == nonNegative(3, 10))
        #expect(p.costModels.PlutusV1.count == 332)
        #expect(p.costModels.PlutusV3.count == 350)
        #expect(p.costModels.PlutusV3.first == 100_788)
        #expect(p.stakeAddressDeposit == 2_000_000)
        #expect(p.protocolVersion.major == 11)
        #expect(try await context.era() == .conway)
    }

    @Test("Address UTxOs decode from the ledger CBOR Nexus sends")
    func utxos() async throws {
        let (context, log) = try await context()
        let utxos = try await context.utxos(address: try Address(from: .string(NexusFixture.address)))
        #expect(utxos.count == 1)
        #expect(utxos.first?.input.transactionId.payload.toHex == NexusFixture.txHash)
        #expect(utxos.first?.output.amount.coin == 1_999_819_715)
        #expect(try utxos.first?.output.address.toBech32() == NexusFixture.address)
        let request = try #require(log.first(SwiftNexusAPI.Operations.GetUtxosByAddress.id))
        #expect(request.query("page") == "1")
        #expect(request.query("pageSize") == "100")
    }

    @Test("A UTxO whose CBOR is for another output is refused")
    func utxosMismatch() async throws {
        let (context, _) = try await context([
            SwiftNexusAPI.Operations.GetUtxosByAddress.id: .json("""
                [{"txHash":"\(NexusFixture.spentTx)","txIndex":0,"cborHex":"\(NexusFixture.cborHex)"}]
                """)
        ])
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(NexusFixture.address)))
        }
    }

    @Test("utxo(input:) reads the output and its spent flag in one call")
    func utxoByInput() async throws {
        let (context, log) = try await context()
        let unspent = TransactionInput(transactionId: try TransactionId(from: .string(NexusFixture.txHash)), index: 0)
        let found = try #require(try await context.utxo(input: unspent))
        #expect(found.isSpent == false)
        #expect(found.0.output.amount.coin == 1_999_819_715)
        #expect(found.0.output.amount.multiAsset.count == 1)
        #expect(found.0.output.datumOption != nil)
        let body = try #require(log.first(SwiftNexusAPI.Operations.GetUtxos.id)?.body)
        #expect(String(decoding: body, as: UTF8.self).contains(NexusFixture.txHash))

        let spent = TransactionInput(transactionId: try TransactionId(from: .string(NexusFixture.spentTx)), index: 0)
        #expect(try await context.utxo(input: spent)?.isSpent == true)

        let (empty, _) = try await self.context([SwiftNexusAPI.Operations.GetUtxos.id: .json("[]")])
        #expect(try await empty.utxo(input: unspent) == nil)
    }

    @Test("Transaction CBOR, and a submit whose echoed hash is checked")
    func transactions() async throws {
        let (context, log) = try await context()
        let cbor = try NexusFixture.transactionCBOR()
        #expect(try await context.transactionCBOR(hash: try TransactionId(from: .string(NexusFixture.txHash))) == cbor)
        #expect(try await context.submitTxCBOR(cbor: cbor) == NexusFixture.txHash)
        let submit = try #require(log.first(SwiftNexusAPI.Operations.SubmitTransaction.id))
        #expect(submit.request.headerFields[.contentType] == "application/cbor")
        #expect(submit.body == cbor)

        let (wrong, _) = try await self.context([
            SwiftNexusAPI.Operations.SubmitTransaction.id: .json("\"\(NexusFixture.spentTx)\"")
        ])
        await #expect(throws: (any Error).self) { _ = try await wrong.submitTxCBOR(cbor: cbor) }
    }

    @Test("Evaluation keys each redeemer by tag and index")
    func evaluate() async throws {
        let (context, _) = try await context()
        let units = try await context.evaluateTxCBOR(cbor: Data([0x84, 0xa0]))
        #expect(units["spend:0"] == ExecutionUnits(mem: 1700, steps: 476_468))
        #expect(units["mint:1"] == ExecutionUnits(mem: 20, steps: 30))
    }

    @Test("Stake account, pools and pool details")
    func stake() async throws {
        let (context, _) = try await context()
        let info = try await context.stakeAddressInfo(address: try Address(from: .string(NexusFixture.stake)))
        #expect(info.first?.active == true)
        #expect(info.first?.rewardAccountBalance == 1_234_567)
        #expect(info.first?.stakeDelegation != nil)

        let pools = try await context.stakePools()
        #expect(pools.count == 1)

        let pool = try await context.stakePoolInfo(poolId: NexusFixture.pool, strict: false)
        #expect(pool.poolParams.cost == 340_000_000)
        #expect(pool.poolParams.pledge == 29_950_000_000)
        #expect(pool.poolParams.margin == unit(3, 4))
        #expect(pool.poolParams.relays?.count == 2)
        #expect(pool.poolParams.poolMetadata != nil)
        #expect(pool.liveStake == 1_000_000)
        guard case .registered = pool.status else {
            Issue.record("status \(String(describing: pool.status))")
            return
        }
    }

    @Test("A pool with a future retirement epoch is retiring")
    func retiringPool() async throws {
        let (context, _) = try await context([
            SwiftNexusAPI.Operations.GetPoolInformation.id: .json("""
                {"poolIdBech32":"\(NexusFixture.pool)","poolStatus":"RETIREMENT","retiringEpoch":335,
                 "marginPct":0.01,"fixedCost":340000000,"pledgeDeclared":0,
                 "rewardAddr":"stake_test1upw8urwa89h677fdp8dwcu5lsdc0jf0m5gsjf4qvdu09ehqycx365",
                 "owners":[],"relays":[],
                 "vrfKeyHash":"d32040ff9a2dc730da9beb39e8d7ee8dae1a8fe06d2735c367b092b5f6c0c0d0"}
                """)
        ])
        let status = try await context.stakePoolInfo(poolId: NexusFixture.pool).status
        guard case .retiring(epoch: 335) = status else {
            Issue.record("status \(String(describing: status))")
            return
        }
    }

    @Test("DRep info, and the empty 404 Nexus sends for an unknown DRep")
    func drepInfo() async throws {
        let drep = try DRep(from: NexusFixture.drep)
        let (context, _) = try await context()
        let info = try await context.drepInfo(drep: drep)
        #expect(info.active == true)
        #expect(info.stake == 400_697_542_339_535)
        #expect(info.deposit == 500_000_000)
        #expect(info.expiry == 340)
        #expect(info.anchor != nil)
        #expect(info.status == .registered)

        let (missing, _) = try await self.context([
            SwiftNexusAPI.Operations.GetGovernanceDRep.id: .empty(status: 404)
        ])
        #expect(try await missing.drepInfo(drep: drep).status == .notRegistered)
    }

    @Test("Open governance actions keep only live ones")
    func openGovActions() async throws {
        let (context, _) = try await context()
        let actions = try await context.openGovActions()
        #expect(actions.count == 1)
        #expect(actions.first?.type == .infoAction)
        #expect(actions.first?.deposit == 1_000_000_000)
        #expect(actions.first?.expiresAfter == 335)
    }

    private var infoAction: GovActionID {
        get throws { GovActionID(transactionID: try TransactionId(from: .string(NexusFixture.txHash)), govActionIndex: 0) }
    }

    @Test("A governance action is read from its transaction, with Nexus's status")
    func govActionInfo() async throws {
        let (context, log) = try await context()
        let info = try await context.govActionInfo(govActionID: try infoAction)
        guard case .infoAction = info.govAction else {
            Issue.record("expected an info action, got \(String(describing: info.govAction))")
            return
        }
        #expect(info.proposedIn == 328)
        #expect(info.expiresAfter == 335)
        #expect(info.status == nil)
        let request = try #require(log.first(SwiftNexusAPI.Operations.GetProposal.id))
        #expect(request.request.path?.contains("\(NexusFixture.txHash)%230") == true)

        let (enacted, _) = try await self.context([SwiftNexusAPI.Operations.GetProposal.id: NexusFixture.proposal(status: "ENACTED")])
        let concluded = try await enacted.govActionInfo(govActionID: try infoAction)
        #expect(concluded.status == .enacted)
        #expect(concluded.enactedEpoch == nil)
    }

    @Test("An action the transaction does not make, or Nexus does not know, throws")
    func govActionMissing() async throws {
        let (context, _) = try await context()
        let second = GovActionID(transactionID: try infoAction.transactionID, govActionIndex: 1)
        await #expect(throws: CardanoChainError.self) { _ = try await context.govActionInfo(govActionID: second) }

        let (missing, _) = try await self.context([SwiftNexusAPI.Operations.GetProposal.id: .empty(status: 404)])
        await #expect(throws: CardanoChainError.self) { _ = try await missing.govActionInfo(govActionID: try infoAction) }

        let (odd, _) = try await self.context([SwiftNexusAPI.Operations.GetProposal.id: NexusFixture.proposal(status: "PONDERING")])
        await #expect(throws: CardanoChainError.self) { _ = try await odd.govActionInfo(govActionID: try infoAction) }
    }

    @Test("Votes: one per voter, the latest, in the order first cast")
    func govActionVotes() async throws {
        let (context, _) = try await context()
        let votes = try await context.govActionVotes(govActionID: try infoAction)
        #expect(votes.deposit == 1_000_000_000)
        #expect(votes.anchor?.anchorUrl.absoluteString.contains("hamster-stake-pool.de") == true)
        #expect(votes.dRepVotes.count == 1)
        #expect(votes.dRepVotes.first?.vote == .no)
        #expect(votes.committeeVotes.count == 1)
        #expect(votes.committeeVotes.first?.vote == .yes)
        guard case .scriptHash(let hot) = votes.committeeVotes.first?.credential.credential else {
            Issue.record("the committee vote should be from a script hot key")
            return
        }
        #expect(hot.payload.toHex == NexusFixture.ccHot)
        #expect(votes.stakePoolVotes.map(\.vote) == [.abstain])
        #expect(try votes.stakePoolVotes.first?.poolOperator == PoolOperator(from: NexusFixture.pool))
    }

    @Test("Every action reads each transaction once")
    func govActionsAll() async throws {
        let list = MockRoute.json("""
            {"items":[{"txHash":"\(NexusFixture.txHash)","index":0,"slot":140301482,"type":"INFO_ACTION","status":"LIVE",
                       "submittedEpoch":328,"expiresEpoch":335}],"page":1,"pageSize":100,"total":1}
            """)
        let (context, log) = try await context([SwiftNexusAPI.Operations.GetProposals.id: list])
        let all = try await context.govActionsAll()
        #expect(all.count == 1)
        #expect(all.first?.expiresAfter == 335)
        #expect(log.all.filter { $0.operationID == SwiftNexusAPI.Operations.TransactionsCbor.id }.count == 1)
    }

    @Test("Committee state, with terms and quorum but no hot credentials")
    func committeeState() async throws {
        let (context, _) = try await context()
        let state = try await context.committeeState()
        #expect(state.members.count == 3)
        #expect(state.threshold == (try UnitInterval(numerator: 2, denominator: 3)))
        #expect(state.members.allSatisfy { $0.hotCredential == nil })
        #expect(state.members.map(\.expiration) == [372, 372, 320])
        #expect(state.members.map { $0.status == .active } == [true, true, false])
        guard case .verificationKeyHash = state.members[2].coldCredential.credential else {
            Issue.record("the third member's cold credential is a key")
            return
        }
    }

    @Test("Committee members by cold credential, and by current hot key only")
    func committeeMembers() async throws {
        let (context, _) = try await context()
        let cold = CommitteeColdCredential(credential: .scriptHash(
            ScriptHash(payload: Data(hex: "84aebcfd3e00d0f87af918fc4b5e00135f407e379893df7e7d392c6a")!)))
        #expect(try await context.committeeMemberInfo(cold: cold).expiration == 372)
        let asKey = CommitteeColdCredential(credential: .verificationKeyHash(
            VerificationKeyHash(payload: Data(hex: "84aebcfd3e00d0f87af918fc4b5e00135f407e379893df7e7d392c6a")!)))
        await #expect(throws: CardanoChainError.self) { _ = try await context.committeeMemberInfo(cold: asKey) }

        let current = CommitteeHotCredential(credential: .scriptHash(
            ScriptHash(payload: Data(hex: "2ea7a78eb914d988b9d368ed88906f3bc9fc5421667dea6a366710ec")!)))
        let member = try await context.committeeMemberInfo(hot: current)
        #expect(member.coldCredential == cold)
        #expect(member.hotCredential == current)
        let replaced = CommitteeHotCredential(credential: .scriptHash(
            ScriptHash(payload: Data(hex: "4a8227024748d7ff9d52cb0ed38b715b8c41833ddfd13c0ddca93d76")!)))
        await #expect(throws: CardanoChainError.self) { _ = try await context.committeeMemberInfo(hot: replaced) }
    }

    @Test("Stake distributions leave out retired DReps and pools without stake")
    func distributions() async throws {
        let pools = MockRoute.json("""
            [{"poolIdBech32":"\(NexusFixture.pool)","poolStatus":"UPDATE","activeStake":900000},
             {"poolIdBech32":"pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy","poolStatus":"RETIRED","activeStake":null}]
            """)
        let (context, _) = try await context([SwiftNexusAPI.Operations.GetPools.id: pools])
        let dreps = try await context.drepStakeDistribution()
        #expect(dreps.map(\.stake) == [400_697_542_339_535, 60_605_456_997_549])
        #expect(try dreps.first?.drep == DRep(from: NexusFixture.drep))
        let spos = try await context.spoStakeDistribution()
        #expect(spos.count == 1)
        #expect(spos.first?.stake == 900_000)
    }

    @Test("Routes Nexus does not serve throw notImplemented")
    func unsupported() async throws {
        let (context, _) = try await context()
        await #expect(throws: CardanoChainError.self) { _ = try await context.treasury() }
        await #expect(throws: CardanoChainError.self) { _ = try await context.kesPeriodInfo(pool: nil, opCert: nil) }
    }
}
