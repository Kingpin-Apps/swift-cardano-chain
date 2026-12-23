import BigInt
import Foundation
import OpenAPIRuntime
import SwiftCardanoCore
import SwiftIagonInsightAPI
import Testing

@testable import SwiftCardanoChain

/// Iagon Insight responses, trimmed from live mainnet answers.
private enum IagonFixture {
    static let address = "addr1wxth3mxy0vsh8a5eyjn36e7a9x8vw02rcjeutmqc4yyll2qj38q0l"
    static let txHash = "f22467c14dc92a2f1ae32addacfab26510a5409821074d1be4cdfb92bc9ec774"
    static let policy = "a0028f350aaabe0545fdcb56b039bfb08e4bb4d8c4d7c3c7d481c235"
    static let stake = "stake1uxxhtq4hegdxjk3a88s4hzmnkhqry9shl3r2pum5tdgyr7qgktlxu"
    static let drep = "drep1000002hneyj7jl9y95m0zxdsg6dp9n9y59lvlm7xjqp4qh2jx7h"

    static let genesis = MockRoute.json("""
        {"success":true,"data":{"network_magic":764824073,"network_id":"mainnet",
         "system_start":"2017-09-23T21:44:51Z","epoch_length":432000,"slot_length":1,
         "slots_per_kes_period":129600,"max_kes_evolutions":62,"security_param":2160,
         "active_slots_coefficient":0.05,"update_quorum":5,"max_lovelace_supply":"45000000000000000"}}
        """)
    static let epoch = MockRoute.json("""
        {"success":true,"data":{"tip":{"slot":205123568,"epoch":672,"epoch_slot":182768},
         "network":{"era":"conway","name":"mainnet","sync_progress":1}}}
        """)
    static let block = MockRoute.json("""
        {"success":true,"data":{"hash":"509af022222804258ca687c80690272362e4fcb0d2c111d1163d468ff97befb9",
         "block_no":14300154,"slot_no":205123568,"epoch_no":672,"epoch_slot":182768}}
        """)
    static let utxos = MockRoute.json("""
        {"success":true,"data":[{"transaction_id":"\(txHash)","output_index":1,"address":"\(address)",
          "value":{"lovelace":130779482083,"assets":{"\(policy).484f534b59":18446744073709551615}},
          "datum_hash":"923918e403bf43c34b4ef6b48eb2ee04babed17320d8d1b9ff9ad086e86f44ec",
          "datum_type":"inline","inline_datum":"d87980","script_hash":null}],
         "pagination":{"limit":100,"offset":0,"hasMore":false}}
        """)
    static let txUTxOs = MockRoute.json("""
        {"success":true,"data":{"hash":"\(txHash)","outputs":[
          {"output_index":1,"address":"\(address)","value":{"lovelace":2000000},"datum_hash":null,"datum_type":null}]}}
        """)
    static let tx = MockRoute.json("""
        {"success":true,"data":{"hash":"\(txHash)","slot_no":205123390}}
        """)
    static func outputs(spentBy: String?, of txHash: String = txHash) -> MockRoute {
        .json("""
            {"success":true,"data":[{"tx_hash":"\(txHash)","output_index":1,"address":"\(address)",
              "value":{"lovelace":2000000},"spent_by":\(spentBy.map { #"{"tx_hash":"\#($0)","slot_no":205123600}"# } ?? "null")}],
             "pagination":{"limit":100,"offset":0,"hasMore":false}}
            """)
    }
    static let account = MockRoute.json("""
        {"success":true,"data":{"stake_address":"\(stake)","active":true,"active_epoch":670,
         "available_rewards":"1234567","pool_id":"pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy",
         "drep_id":null}}
        """)
    static let evaluation = MockRoute.json("""
        {"success":true,"data":[{"index":0,"purpose":"spend","memory":1700,"cpu":476468},
                                {"index":1,"purpose":"mint","memory":20,"cpu":30}]}
        """)
    static let drepInfo = MockRoute.json("""
        {"success":true,"data":{"drep_id":"\(drep)","hex":"7bdef7aaf3c925e97ca42d36f119b0469a12cca4a17ecfefc6900350",
         "active":true,"deposit":"500000000","voting_power":"26520469480928","active_until":690,
         "anchor_url":"https://drep.one/drep.jsonld"}}
        """)
    static let proposals = MockRoute.json("""
        {"success":true,"data":[
          {"tx_hash":"\(txHash)","cert_index":0,"type":"TreasuryWithdrawals","deposit":"100000000000",
           "expiration_epoch":680,"anchor_url":"https://example.com/a.json",
           "anchor_hash":"ff1d057de43f4f58adda2a31db958d3a8caf6982f44175116deb5cfa5b854912"},
          {"tx_hash":"\(txHash)","cert_index":1,"type":"InfoAction","deposit":"100000000000",
           "expiration_epoch":680,"enacted_epoch":671}],
         "pagination":{"limit":100,"offset":0,"hasMore":false}}
        """)

    static var all: [String: MockRoute] {
        [
            SwiftIagonInsightAPI.Operations.GetGenesis.id: genesis,
            SwiftIagonInsightAPI.Operations.GetEpochsLatest.id: epoch,
            SwiftIagonInsightAPI.Operations.GetEpochsLatestParameters.id: .file("iagon/parameters"),
            SwiftIagonInsightAPI.Operations.GetBlocksLatest.id: block,
            SwiftIagonInsightAPI.Operations.GetUtxosAddressAddress.id: utxos,
            SwiftIagonInsightAPI.Operations.GetTxsTxHashUtxos.id: txUTxOs,
            SwiftIagonInsightAPI.Operations.GetTxTxHash.id: tx,
            SwiftIagonInsightAPI.Operations.GetOutputsAddressAddress.id: outputs(spentBy: nil),
            SwiftIagonInsightAPI.Operations.GetAccountsStakeAddress.id: account,
            SwiftIagonInsightAPI.Operations.PostTxEvaluate.id: evaluation,
            SwiftIagonInsightAPI.Operations.GetGovernanceDrepsDrepId.id: drepInfo,
            SwiftIagonInsightAPI.Operations.GetGovernanceProposals.id: proposals,
        ]
    }
}

@Suite("Iagon Insight chain context")
struct IagonInsightTests {
    private func context(
        _ overrides: [String: MockRoute] = [:], network: SwiftCardanoCore.Network = .mainnet
    ) async throws -> (IagonInsightChainContext, RequestLog) {
        let transport = MockRouteTransport(routes: IagonFixture.all.merging(overrides) { $1 })
        let client = SwiftIagonInsightAPI.Client(
            serverURL: URL(string: try IagonInsightChainContext.baseURL(for: network))!, transport: transport)
        let context = try await IagonInsightChainContext(
            apiKey: "iagi_fake", network: network, environmentVariable: nil, client: client)
        return (context, transport.log)
    }

    @Test("Base URLs, and no other networks")
    func urls() async throws {
        #expect(try IagonInsightChainContext.baseURL(for: .mainnet) == "https://mainnet.insight.iagon.com")
        #expect(try IagonInsightChainContext.baseURL(for: .preprod) == "https://preprod.insight.iagon.com")
        #expect(try IagonInsightChainContext.baseURL(for: .preview) == "https://preview.insight.iagon.com")
        let preview = try await IagonInsightChainContext(apiKey: "iagi_fake", network: .preview)
        #expect(preview.networkId == .testnet)
        await #expect(throws: CardanoChainError.self) {
            _ = try await IagonInsightChainContext(apiKey: "iagi_fake", network: .sanchonet)
        }
    }

    @Test("A missing key throws before any request")
    func missingKey() async {
        await #expect(throws: CardanoChainError.self) {
            _ = try await IagonInsightChainContext(
                apiKey: nil, network: .mainnet, environmentVariable: "SWIFT_CARDANO_CHAIN_TEST_UNSET")
        }
    }

    @Test("Name, type and network")
    func identity() async throws {
        let (mainnet, _) = try await context()
        let (preprod, _) = try await context(network: .preprod)
        #expect(mainnet.name == "Iagon Insight")
        #expect(mainnet.type == .online)
        #expect(mainnet.networkId == .mainnet)
        #expect(preprod.networkId == .testnet)
    }

    @Test("Genesis parameters, epoch and tip")
    func chainState() async throws {
        let (context, _) = try await context()
        let genesis = try await context.genesisParameters()
        #expect(genesis.networkMagic == 764_824_073)
        #expect(genesis.epochLength == 432_000)
        #expect(genesis.systemStart == ISO8601DateFormatter().date(from: "2017-09-23T21:44:51Z"))
        #expect(genesis.activeSlotsCoefficient == unit(1, 20))
        #expect(try await context.epoch() == 672)
        #expect(try await context.lastBlockSlot() == 205_123_568)
        let tip = try await context.chainTip()
        #expect(tip.block == 14_300_154)
        #expect(tip.slotInEpoch == 182_768)
    }

    @Test("Protocol parameters are exact, with ledger-ordered cost models")
    func protocolParameters() async throws {
        let (context, log) = try await context()
        let p = try await context.protocolParameters()
        #expect(p.executionUnitPrices.priceMemory == nonNegative(577, 10_000))
        #expect(p.executionUnitPrices.priceSteps == nonNegative(721, 10_000_000))
        #expect(p.monetaryExpansion == unit(3, 1000))
        #expect(p.treasuryCut == unit(1, 5))
        #expect(p.costModels.PlutusV1.count == 332)
        #expect(p.costModels.PlutusV2.count == 332)
        #expect(p.costModels.PlutusV3.count == 350)
        #expect(p.costModels.PlutusV3.first == 100_788)
        #expect(p.collateralPercentage == 150)
        #expect(p.protocolVersion.major >= 10)
        #expect(log.first(SwiftIagonInsightAPI.Operations.GetEpochsLatestParameters.id)?.query("costModels") == "true")
        #expect(try await context.era() == .conway)
    }

    @Test("UTxOs carry inline datums and full-range asset quantities")
    func utxos() async throws {
        let (context, log) = try await context()
        let utxos = try await context.utxos(address: try Address(from: .string(IagonFixture.address)))
        #expect(utxos.count == 1)
        let utxo = try #require(utxos.first)
        #expect(utxo.input.transactionId.payload.toHex == IagonFixture.txHash)
        #expect(utxo.input.index == 1)
        #expect(utxo.output.amount.coin == 130_779_482_083)
        let policy = try ScriptHash(from: .string(IagonFixture.policy))
        #expect(utxo.output.amount.multiAsset[policy]?[try AssetName(from: .string("484f534b59"))] == BigInt(UInt64.max))
        #expect(utxo.output.datumOption != nil)
        #expect(utxo.output.datumHash == nil)
        #expect(log.first(SwiftIagonInsightAPI.Operations.GetUtxosAddressAddress.id)?.query("cbor") == "true")
    }

    /// A transaction with an output at index 1 that holds `script`, and the routes that serve it.
    private func transaction(
        script: ScriptType? = nil, asCollateralReturn: Bool = false
    ) throws -> (input: TransactionInput, routes: [String: MockRoute]) {
        let address = try Address(from: .string(IagonFixture.address))
        let plain = TransactionOutput(address: address, amount: Value(coin: 1_000_000))
        let held = TransactionOutput(address: address, amount: Value(coin: 2_000_000), script: script)
        let spent = TransactionInput(
            transactionId: try TransactionId(from: .string(IagonFixture.txHash)), index: 0)
        let body = TransactionBody(
            inputs: .list([spent]), outputs: asCollateralReturn ? [plain] : [plain, held], fee: 200_000,
            collateralReturn: asCollateralReturn ? held : nil)
        // Read back as the provider's bytes are, so the id is taken over those bytes.
        let cbor = try Transaction(
            transactionBody: body, transactionWitnessSet: TransactionWitnessSet()).toCBORData()
        let id = try Transaction.fromCBOR(data: cbor).transactionBody.id
        return (TransactionInput(transactionId: id, index: 1), [
            SwiftIagonInsightAPI.Operations.GetTxsTxHashCbor.id: .json(
                #"{"success":true,"data":{"tx_hash":"\#(id.payload.toHex)","cbor":"\#(cbor.toHex)"}}"#),
            SwiftIagonInsightAPI.Operations.GetOutputsAddressAddress.id: IagonFixture.outputs(
                spentBy: nil, of: id.payload.toHex),
        ])
    }

    @Test("utxo(input:) reads spending from the address's output history")
    func utxoByInput() async throws {
        let (input, routes) = try transaction()
        let (unspent, log) = try await context(routes)
        let found = try #require(try await unspent.utxo(input: input))
        #expect(found.isSpent == false)
        #expect(found.0.output.amount.coin == 2_000_000)
        #expect(found.0.output.script == nil)
        #expect(log.first(SwiftIagonInsightAPI.Operations.GetOutputsAddressAddress.id)?.query("fromSlot") == "205123390")

        let (spent, _) = try await context(routes.merging([
            SwiftIagonInsightAPI.Operations.GetOutputsAddressAddress.id: IagonFixture.outputs(
                spentBy: IagonFixture.txHash, of: input.transactionId.payload.toHex)
        ]) { $1 })
        #expect(try await spent.utxo(input: input)?.isSpent == true)

        let missing = TransactionInput(transactionId: input.transactionId, index: 7)
        #expect(try await unspent.utxo(input: missing) == nil)
    }

    @Test("utxo(input:) reads the reference script, which its route leaves out, from the transaction", arguments: [false, true])
    func utxoByInputWithScript(asCollateralReturn: Bool) async throws {
        let scripts: [ScriptType] = [
            .plutusV3Script(PlutusV3Script(data: Data(hex: "450101002499"))),
            .nativeScript(.scriptPubkey(ScriptPubkey(
                keyHash: VerificationKeyHash(payload: Data(repeating: 7, count: 28))))),
        ]
        for script in scripts {
            let (input, routes) = try transaction(script: script, asCollateralReturn: asCollateralReturn)
            let (context, _) = try await context(routes)
            let found = try #require(try await context.utxo(input: input)?.0.output.script)
            #expect(try scriptHash(script: found) == scriptHash(script: script))
        }
    }

    @Test("utxo(input:) finds no script on a Byron transaction, which has another layout")
    func utxoByInputByron() async throws {
        let cbor = "839f8200d8185824825820c8b94c298792ea5f6805abe7877e0dacc78acf88c71e24b8b27d159ba20fb75000ff9f8282d818584283581cdc6a2c8e1609988d17f9fe51dedbbc64bf7dfa1f0ccccc7d32c0bc71a101581e581c3054e511bd5acd7f957464414128eee0f7a4fe0cf00af42f96c189e6001ad9e34c5b1b00000011364229648282d818584283581c774f81cc4ab27da0372bba4fa99b2ed3d656809a4089669d1eea8551a101581e581c5174c877950fc252d71656e17f4d7b558f997cca988745ac13fe8b7b001a69faf8311a223998c0ffa0"
        var (_, routes) = try transaction()
        routes[SwiftIagonInsightAPI.Operations.GetTxsTxHashCbor.id] =
            .json(#"{"success":true,"data":{"cbor":"\#(cbor)"}}"#)
        let (input, _) = try transaction()
        let (context, _) = try await context(routes)
        let found = try #require(try await context.utxo(input: input))
        #expect(found.0.output.script == nil)
    }

    @Test("utxo(input:) throws when the transaction sent is another one")
    func utxoByInputWrongTransaction() async throws {
        let (_, routes) = try transaction()
        let other = TransactionInput(
            transactionId: try TransactionId(from: .string(IagonFixture.txHash)), index: 1)
        let (context, _) = try await context(routes)
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: other) }
    }

    @Test("Stake account")
    func stakeAddressInfo() async throws {
        let (context, _) = try await context()
        let info = try await context.stakeAddressInfo(address: try Address(from: .string(IagonFixture.stake)))
        #expect(info.count == 1)
        #expect(info[0].active == true)
        #expect(info[0].activeEpoch == 670)
        #expect(info[0].rewardAccountBalance == 1_234_567)
        #expect(info[0].stakeDelegation != nil)
        #expect(info[0].voteDelegation == nil)
    }

    @Test("Evaluation keys each redeemer by tag and index")
    func evaluate() async throws {
        let (context, log) = try await context()
        let units = try await context.evaluateTxCBOR(cbor: Data([0x84, 0xa0]))
        #expect(units["spend:0"] == ExecutionUnits(mem: 1700, steps: 476_468))
        #expect(units["mint:1"] == ExecutionUnits(mem: 20, steps: 30))
        let body = try #require(log.first(SwiftIagonInsightAPI.Operations.PostTxEvaluate.id)?.body)
        #expect(String(decoding: body, as: UTF8.self).contains("84a0"))
    }

    @Test("DRep info, and an unknown DRep")
    func drepInfo() async throws {
        let drep = try DRep(from: IagonFixture.drep)
        let (context, _) = try await context()
        let info = try await context.drepInfo(drep: drep)
        #expect(info.active == true)
        #expect(info.stake == 26_520_469_480_928)
        #expect(info.deposit == 500_000_000)
        #expect(info.expiry == 690)
        #expect(info.status == .registered)

        let (missing, _) = try await self.context([
            SwiftIagonInsightAPI.Operations.GetGovernanceDrepsDrepId.id:
                .json(#"{"success":false,"error":"DRep not found"}"#, status: 404)
        ])
        #expect(try await missing.drepInfo(drep: drep).status == .notRegistered)
    }

    @Test("Open governance actions leave out concluded ones")
    func openGovActions() async throws {
        let (context, _) = try await context()
        let actions = try await context.openGovActions()
        #expect(actions.count == 1)
        #expect(actions.first?.type == .treasuryWithdrawalsAction)
        #expect(actions.first?.govActionId.govActionIndex == 0)
        #expect(actions.first?.expiresAfter == 680)
        #expect(actions.first?.anchor != nil)
    }

    @Test("A governance action is read from its transaction, with the list's epochs")
    func govActionInfo() async throws {
        let url = Bundle.module.url(forResource: "nexus/transaction-cbor", withExtension: "json", subdirectory: "data")!
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let txHash = object["txHash"] as! String
        let cbor = object["cbor"] as! String
        let (context, _) = try await context([
            SwiftIagonInsightAPI.Operations.GetGovernanceProposals.id: .json("""
                {"success":true,"data":[
                  {"tx_hash":"\(txHash)","cert_index":0,"type":"InfoAction","deposit":"1000000000",
                   "expiration_epoch":335,"expired_epoch":336}],
                 "pagination":{"limit":100,"offset":0,"hasMore":false}}
                """),
            SwiftIagonInsightAPI.Operations.GetTxsTxHashCbor.id: .json(#"{"success":true,"data":{"cbor":"\#(cbor)"}}"#),
        ])
        let id = GovActionID(transactionID: try TransactionId(from: .string(txHash)), govActionIndex: 0)
        let info = try await context.govActionInfo(govActionID: id)
        guard case .infoAction = info.govAction else {
            Issue.record("expected an info action, got \(String(describing: info.govAction))")
            return
        }
        #expect(info.expiresAfter == 335)
        #expect(info.expiredEpoch == 336)
        #expect(info.status == .expired)
        #expect(info.proposedIn == nil)

        let other = GovActionID(transactionID: try TransactionId(from: .string(IagonFixture.txHash)), govActionIndex: 7)
        await #expect(throws: CardanoChainError.self) { _ = try await context.govActionInfo(govActionID: other) }
    }

    @Test("Routes Iagon does not serve throw notImplemented")
    func unsupported() async throws {
        let (context, _) = try await context()
        await #expect(throws: CardanoChainError.self) { _ = try await context.committeeState() }
        await #expect(throws: CardanoChainError.self) { _ = try await context.drepStakeDistribution() }
        await #expect(throws: CardanoChainError.self) { _ = try await context.spoStakeDistribution() }
        await #expect(throws: CardanoChainError.self) { _ = try await context.govActionsAll() }
    }
}
