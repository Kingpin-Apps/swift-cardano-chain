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
        {"success":true,"data":{"hash":"\(txHash)","outputs":[\(txRow())]}}
        """)
    static func txRow(
        index: Int = 1, address: String = address, lovelace: Int = 2_000_000, assets: String = "{}", extra: String = ""
    ) -> String {
        """
        {"output_index":\(index),"address":"\(address)","value":{"lovelace":\(lovelace),"assets":\(assets)}\(extra)}
        """
    }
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
        {"success":true,"data":{"drep_id":"\(drep)","hex":"7bdef7aaf3c925e97ca42d36f119b0469a12cca4a17ecfefc6900350","has_script":false,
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
            SwiftIagonInsightAPI.Operations.GetTxsTxHashUtxos.id: .json(
                #"{"success":true,"data":{"hash":"\#(id.payload.toHex)","outputs":[\#(IagonFixture.txRow())]}}"#),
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
        let byron = try Address(from: .bytes(Data(hex: "82d818584283581cdc6a2c8e1609988d17f9fe51dedbbc64bf7dfa1f0ccccc7d32c0bc71a101581e581c3054e511bd5acd7f957464414128eee0f7a4fe0cf00af42f96c189e6001ad9e34c5b")))
        var (input, routes) = try transaction()
        routes[SwiftIagonInsightAPI.Operations.GetTxsTxHashCbor.id] =
            .json(#"{"success":true,"data":{"cbor":"\#(cbor)"}}"#)
        let (shelley, _) = try await context(routes)
        // No output of a Byron transaction is at a Shelley address.
        await #expect(throws: CardanoChainError.self) { _ = try await shelley.utxo(input: input) }

        let text = try #require(byron.byronAddress).toBase58()
        routes[SwiftIagonInsightAPI.Operations.GetTxsTxHashUtxos.id] = .json(
            #"{"success":true,"data":{"outputs":[\#(IagonFixture.txRow(index: 0, address: text, lovelace: 73_924_684_132))]}}"#)
        input = TransactionInput(transactionId: input.transactionId, index: 0)
        routes[SwiftIagonInsightAPI.Operations.GetOutputsAddressAddress.id] = .json("""
            {"success":true,"data":[{"tx_hash":"\(input.transactionId.payload.toHex)","output_index":0,
              "address":"\(text)","value":{"lovelace":73924684132},"spent_by":null}],
             "pagination":{"limit":100,"offset":0,"hasMore":false}}
            """)
        let (context, _) = try await context(routes)
        let found = try #require(try await context.utxo(input: input))
        #expect(found.0.output.script == nil)
        #expect(found.0.output.address == byron)
    }

    @Test("utxo(input:) throws when the transaction sent is another one")
    func utxoByInputWrongTransaction() async throws {
        var (_, routes) = try transaction()
        routes[SwiftIagonInsightAPI.Operations.GetTxsTxHashUtxos.id] = IagonFixture.txUTxOs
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
        let cbor = transactionCBOR(redeemers: ["spend:0", "mint:1"])
        let units = try await context.evaluateTxCBOR(cbor: cbor)
        #expect(units["spend:0"] == ExecutionUnits(mem: 1700, steps: 476_468))
        #expect(units["mint:1"] == ExecutionUnits(mem: 20, steps: 30))
        let body = try #require(log.first(SwiftIagonInsightAPI.Operations.PostTxEvaluate.id)?.body)
        #expect(String(decoding: body, as: UTF8.self).contains(cbor.toHex))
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

    // MARK: - Replies that are incomplete, contradictory or about something else

    typealias Ops = SwiftIagonInsightAPI.Operations

    private func context(
        answer: @escaping @Sendable (SeenRequest) -> MockRoute?
    ) async throws -> (IagonInsightChainContext, RequestLog) {
        let transport = MockRouteTransport(routes: IagonFixture.all, answer: answer)
        let client = SwiftIagonInsightAPI.Client(
            serverURL: URL(string: try IagonInsightChainContext.baseURL(for: .mainnet))!, transport: transport)
        return (try await IagonInsightChainContext(
            apiKey: "iagi_fake", network: .mainnet, environmentVariable: nil, client: client), transport.log)
    }

    private static func row(
        _ index: Int, tx: String = IagonFixture.txHash, address: String? = IagonFixture.address, extra: String = ""
    ) -> String {
        let address = address.map { #""address":"\#($0)","# } ?? ""
        return #"{"transaction_id":"\#(tx)","output_index":\#(index),\#(address)"value":{"lovelace":\#(1_000_000 + index)}\#(extra)}"#
    }

    private static func page(_ rows: [String], hasMore: Bool, slot: Int? = 100) -> MockRoute {
        let slot = slot.map { #","last_updated":{"slot_no":\#($0)}"# } ?? ""
        return .json(
            #"{"success":true,"data":[\#(rows.joined(separator: ","))],"pagination":{"hasMore":\#(hasMore)}\#(slot)}"#)
    }

    private var address: Address { get throws { try Address(from: .string(IagonFixture.address)) } }

    @Test("A longer list is read at one slot, however short its pages are")
    func pagesAtOneSlot() async throws {
        let (context, log) = try await context { request in
            guard request.operationID == Ops.GetUtxosAddressAddress.id else { return nil }
            let offset = request.query("offset").flatMap { Int($0) } ?? 0
            // Read without the slot, output 1 is spent after the first page.
            var all = Array(0..<150)
            if offset > 0, request.query("atSlot") != "100" { all.remove(at: 1) }
            let rows = all.dropFirst(offset).prefix(50)
            return Self.page(rows.map { Self.row($0) }, hasMore: offset + rows.count < all.count)
        }
        let utxos = try await context.utxos(address: address)
        #expect(utxos.map { Int($0.input.index) } == Array(0..<150))
        #expect(log.all.filter { $0.operationID == Ops.GetUtxosAddressAddress.id }.map { $0.query("atSlot") }
            == [nil, "100", "100", "100"])
    }

    @Test("A page that is missing, or is empty and says there are more, throws", arguments: [
        #"{"success":false,"error":"backend unavailable"}"#,
        #"{"success":true}"#,
        #"{"success":true,"data":[],"pagination":{"limit":100,"offset":100,"hasMore":true}}"#,
    ], [0, 100])
    func brokenPage(_ body: String, at broken: Int) async throws {
        let (context, _) = try await context { request in
            guard request.operationID == Ops.GetUtxosAddressAddress.id else { return nil }
            return request.query("offset") == "\(broken)"
                ? .json(body) : Self.page((0..<100).map { Self.row($0) }, hasMore: true)
        }
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxos(address: address) }
    }

    @Test("An address without outputs has an empty list")
    func emptyAddress() async throws {
        let (context, _) = try await context([Ops.GetUtxosAddressAddress.id: Self.page([], hasMore: false)])
        #expect(try await context.utxos(address: address).isEmpty)
    }

    @Test("A list that names an output twice, or needs a slot it does not give, throws")
    func repeatedOutput() async throws {
        let (twice, _) = try await context([
            Ops.GetUtxosAddressAddress.id: Self.page([Self.row(1), Self.row(1)], hasMore: false)])
        await #expect(throws: CardanoChainError.self) { _ = try await twice.utxos(address: address) }
        let (slotless, _) = try await context([
            Ops.GetUtxosAddressAddress.id: Self.page([Self.row(1)], hasMore: true, slot: nil)])
        await #expect(throws: CardanoChainError.self) { _ = try await slotless.utxos(address: address) }
    }

    @Test("A proposal list shorter than its total throws")
    func shortProposals() async throws {
        let (context, _) = try await context([
            Ops.GetGovernanceProposals.id: .json(
                #"{"success":true,"data":[],"pagination":{"limit":100,"offset":0,"total":3,"hasMore":false}}"#)])
        await #expect(throws: CardanoChainError.self) { _ = try await context.openGovActions() }
    }

    @Test("Outputs of another address, or of none, are refused", arguments: [
        "addr1vy3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs44r503", nil,
    ])
    func otherAddress(_ other: String?) async throws {
        let (context, _) = try await context([
            Ops.GetUtxosAddressAddress.id: Self.page([Self.row(0, address: other)], hasMore: false)])
        await #expect(throws: (any Error).self) { _ = try await context.utxos(address: address) }
    }

    private static let datum = "923918e403bf43c34b4ef6b48eb2ee04babed17320d8d1b9ff9ad086e86f44ec"

    @Test("A datum that contradicts its hash or its type is refused", arguments: [
        #","datum_hash":"\#(datum)","datum_type":"inline","inline_datum":"d87a80""#,
        #","datum_hash":"\#(datum)","datum_type":null,"inline_datum":"d87980""#,
        #","datum_hash":"\#(datum)","datum_type":"hash","inline_datum":"d87980""#,
        #","datum_hash":null,"datum_type":"hash","inline_datum":null"#,
        #","datum_hash":null,"datum_type":"inline","inline_datum":null"#,
    ])
    func contradictoryDatum(_ extra: String) async throws {
        let (context, _) = try await context([
            Ops.GetUtxosAddressAddress.id: Self.page([Self.row(0, extra: extra)], hasMore: false)])
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxos(address: address) }
    }

    @Test("A datum by hash, inline, and none at all")
    func datums() async throws {
        let (context, _) = try await context([
            Ops.GetUtxosAddressAddress.id: Self.page([
                Self.row(0, extra: #","datum_hash":"\#(Self.datum)","datum_type":"hash","inline_datum":null"#),
                Self.row(1, extra: #","datum_hash":"\#(Self.datum)","datum_type":"inline","inline_datum":"d87980""#),
                Self.row(2, extra: #","datum_hash":null,"datum_type":null,"inline_datum":null"#),
            ], hasMore: false)])
        let outputs = try await context.utxos(address: address).map(\.output)
        #expect(outputs[0].datumHash?.payload.toHex == Self.datum)
        #expect(outputs[1].datumOption != nil && outputs[1].datumHash == nil)
        #expect(outputs[2].datumOption == nil && outputs[2].datumHash == nil)
    }

    // MARK: Native reference scripts

    private func carrierRoutes(_ carrier: ScriptCarrier, json: String) -> [String: MockRoute] {
        [
            Ops.GetUtxosAddressAddress.id: Self.page([
                Self.row(3),
                Self.row(0, tx: carrier.id, extra: #","script_hash":"\#(carrier.hash)""#),
            ], hasMore: false),
            Ops.GetScriptsScriptHash.id: .json(
                #"{"success":true,"data":{"script_hash":"\#(carrier.hash)","type":"timelock"}}"#),
            Ops.GetScriptsScriptHashJson.id: .json(#"{"success":true,"data":\#(json)}"#),
            Ops.GetTxsTxHashCbor.id: .json(#"{"success":true,"data":{"cbor":"\#(carrier.cbor.toHex)"}}"#),
        ]
    }

    @Test("A native script whose JSON does not give its hash is read from its transaction",
          arguments: ScriptCarrier.unusual.indices)
    func unusualNativeScript(_ index: Int) async throws {
        let unusual = ScriptCarrier.unusual[index]
        let carrier = try ScriptCarrier(script: unusual.script, at: IagonFixture.address)
        let (context, _) = try await context(carrierRoutes(carrier, json: unusual.json))
        let utxos = try await context.utxos(address: address)
        #expect(utxos.count == 2)
        let script = try #require(utxos.first { $0.input == carrier.input }?.output.script)
        #expect(try scriptHash(script: script).payload.toHex == carrier.hash)
    }

    @Test("A script that cannot be read at all leaves the other outputs in the error")
    func unreadableNativeScript() async throws {
        let unusual = ScriptCarrier.unusual[0]
        let carrier = try ScriptCarrier(script: unusual.script, at: IagonFixture.address)
        var routes = carrierRoutes(carrier, json: unusual.json)
        routes[Ops.GetTxsTxHashCbor.id] = .json(#"{"success":false}"#, status: 404)
        let (context, _) = try await context(routes)
        let error = await #expect(throws: IncompleteListError<UTxO>.self) {
            _ = try await context.utxos(address: address)
        }
        #expect(error?.readable.map(\.input.index) == [3])
        #expect(error?.unreadable.map(\.id) == ["\(carrier.id)#0"])
    }

    // MARK: utxo(input:)

    private func routes(row: String, hash: String? = nil) throws -> (TransactionInput, [String: MockRoute]) {
        var (input, routes) = try transaction()
        routes[Ops.GetTxsTxHashUtxos.id] = .json(
            #"{"success":true,"data":{"hash":"\#(hash ?? input.transactionId.payload.toHex)","outputs":[\#(row)]}}"#)
        return (input, routes)
    }

    @Test("utxo(input:) refuses a row that is not the output in the transaction", arguments: [
        IagonFixture.txRow(lovelace: 900_000_000),
        IagonFixture.txRow(address: "addr1vy3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs44r503"),
        IagonFixture.txRow(assets: #"{"\#(IagonFixture.policy).54":1}"#),
        IagonFixture.txRow(extra: #","datum_type":"hash","datum_hash":"\#(datum)""#),
        IagonFixture.txRow(extra: #","script_hash":"\#(String(repeating: "ab", count: 28))""#),
    ])
    func contradictedRow(_ row: String) async throws {
        let (input, routes) = try routes(row: row)
        let (context, _) = try await context(routes)
        await #expect(throws: (any Error).self) { _ = try await context.utxo(input: input) }
    }

    @Test("utxo(input:) refuses a reply for another transaction, and an output its transaction lacks")
    func otherTransaction() async throws {
        let (input, other) = try routes(row: IagonFixture.txRow(), hash: IagonFixture.txHash)
        let (context, _) = try await context(other)
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: input) }

        let (_, extra) = try routes(row: IagonFixture.txRow(index: 7))
        let (lacking, _) = try await self.context(extra)
        let seventh = TransactionInput(transactionId: input.transactionId, index: 7)
        await #expect(throws: CardanoChainError.self) { _ = try await lacking.utxo(input: seventh) }
    }

    // MARK: Accounts, pools and DReps

    private static let pool = "pool1xytvsd9qnvqxpthh9p8k85e823trvn3npxeur8kr9zhkqz5uls9"

    /// Iagon's reply for ``pool``, with `overrides` in place of its fields; `nil` leaves one out.
    private static func poolReply(_ overrides: [String: String?] = [:]) -> MockRoute {
        var fields: [String: String] = [
            "pool_id": #""\#(pool)""#,
            "vrf_key_hash": #""1ce187444d11030da18d8960da37b83eb9e52f4debdbed4da4d99d0b24262a04""#,
            "pledge": #""250000000000""#, "margin": "0.01", "fixed_cost": #""340000000""#,
            "reward_account": #""stake1u8plg2m74lnyqxr6m26gwf2n95a45d37pmj8vk8f4k92masjk6gw0""#,
            "owners": #"["stake1u8plg2m74lnyqxr6m26gwf2n95a45d37pmj8vk8f4k92masjk6gw0"]"#,
            "relays": #"[{"dns":"gateway.adavault.com","port":4021}]"#,
            "active_stake": #""1""#, "live_stake": #""2""#, "status": #""active""#,
        ]
        for (key, value) in overrides { fields[key] = value }
        return .json(#"{"success":true,"data":{"# + fields.map { #""\#($0)":\#($1)"# }.joined(separator: ",") + "}}")
    }

    @Test("A complete pool record is read, with or without a status")
    func pool() async throws {
        let (context, _) = try await context([Ops.GetPoolsPoolId.id: Self.poolReply()])
        let pool = try await context.stakePoolInfo(poolId: Self.pool, strict: false)
        #expect(pool.poolParams.pledge == 250_000_000_000)
        #expect(pool.poolParams.poolOwners.count == 1)
        guard case .registered = pool.status else {
            Issue.record("status \(String(describing: pool.status))")
            return
        }
        let (bare, _) = try await self.context([Ops.GetPoolsPoolId.id: Self.poolReply(["status": nil])])
        #expect(try await bare.stakePoolInfo(poolId: Self.pool, strict: false).status == nil)
    }

    @Test("A pool record without its owners or relays, with an unknown status, or of another pool throws",
          arguments: [
            ["owners": nil], ["relays": nil], ["status": #""suspended""#], ["pool_id": nil],
            ["pool_id": #""pool16fyda57p3c8gp5r6gmcq5tvqsp6mnzwvkxswgznkuh8wztrp6vv""#],
          ] as [[String: String?]])
    func incompletePool(_ overrides: [String: String?]) async throws {
        let (context, _) = try await context([Ops.GetPoolsPoolId.id: Self.poolReply(overrides)])
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.stakePoolInfo(poolId: Self.pool, strict: false)
        }
    }

    @Test("A slow metadata server does not hold a pool's details")
    func slowMetadataServer() async throws {
        let server = try LoopbackFileServer(document: PoolMetadataDownloadTests.document, pause: 200_000)
        defer { withExtendedLifetime(server) {} }
        let url = "http://127.0.0.1:\(server.port)/m.json", hash = String(repeating: "ab", count: 32)
        let (context, _) = try await context([
            Ops.GetPoolsPoolId.id: Self.poolReply(["metadata_url": "\"\(url)\"", "metadata_hash": "\"\(hash)\""])
        ])
        try await PoolMetadataDownload.$limit.withValue(.milliseconds(200)) {
            let start = ContinuousClock.now
            let pool = try await context.stakePoolInfo(poolId: Self.pool, strict: false)
            #expect(pool.poolParams.poolMetadata?.poolMetadataHash?.payload.toHex == hash)
            await #expect(throws: CardanoChainError.self) {
                _ = try await context.stakePoolInfo(poolId: Self.pool, strict: true)
            }
            #expect(ContinuousClock.now - start < .seconds(10))
        }
    }

    @Test("A metadata hash that is not 32 bytes stays readable", arguments: [
        "abcd", String(repeating: "ab", count: 28),
    ])
    func shortMetadataHash(_ hash: String) async throws {
        let (context, _) = try await context([
            Ops.GetPoolsPoolId.id: Self.poolReply([
                "metadata_url": #""http://127.0.0.1:9/m.json""#, "metadata_hash": "\"\(hash)\""])
        ])
        let pool = try await context.stakePoolInfo(poolId: Self.pool, strict: false)
        #expect(pool.poolParams.poolMetadata?.poolMetadataHash?.payload.toHex == hash)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.stakePoolInfo(poolId: Self.pool, strict: true)
        }
    }

    @Test("An account without its rewards, or another account, throws", arguments: [
        #""stake_address":"\#(IagonFixture.stake)","active":true,"rewards_sum":"1234567","withdrawn_rewards":"0""#,
        #""stake_address":"stake1u99z3t8vv0ujswmnxfncyu5mfx42qd66njp22ka6gfga38g60qmsc","active":true,"available_rewards":"999""#,
        #""active":true,"available_rewards":"999""#,
    ])
    func incompleteAccount(_ fields: String) async throws {
        let (context, _) = try await context([
            Ops.GetAccountsStakeAddress.id: .json(#"{"success":true,"data":{\#(fields)}}"#)])
        await #expect(throws: (any Error).self) {
            _ = try await context.stakeAddressInfo(address: try Address(from: .string(IagonFixture.stake)))
        }
    }

    private static let drepIdentity =
        #""drep_id":"\#(IagonFixture.drep)","hex":"7bdef7aaf3c925e97ca42d36f119b0469a12cca4a17ecfefc6900350","has_script":false"#

    @Test("A DRep record without its stake or activity, or of another DRep, throws", arguments: [
        drepIdentity + #","active":true,"deposit":"500000000","voting_power_epoch":671,"active_until":690"#,
        drepIdentity + #","deposit":"500000000","voting_power":"7","active_until":690"#,
        #""active":true,"deposit":"500000000","voting_power":"7""#,
        drepIdentity.replacingOccurrences(of: "7bdef7", with: "7bdef8") + #","active":true,"voting_power":"7""#,
        drepIdentity.replacingOccurrences(of: "false", with: "true") + #","active":true,"voting_power":"7""#,
        "",
    ])
    func incompleteDRep(_ fields: String) async throws {
        let (context, _) = try await context([
            Ops.GetGovernanceDrepsDrepId.id: .json(#"{"success":true,"data":{\#(fields)}}"#)])
        let drep = try DRep(from: IagonFixture.drep)
        await #expect(throws: CardanoChainError.self) { _ = try await context.drepInfo(drep: drep) }
    }

    @Test("A DRep without a deposit is retired only when it is not active", arguments: [true, false])
    func drepWithoutDeposit(active: Bool) async throws {
        let (context, _) = try await context([
            Ops.GetGovernanceDrepsDrepId.id: .json(
                #"{"success":true,"data":{\#(Self.drepIdentity),"active":\#(active),"deposit":null,"voting_power":"7"}}"#)])
        let info = try await context.drepInfo(drep: try DRep(from: IagonFixture.drep))
        #expect(info.status == (active ? nil : .retired))
        #expect(info.stake == 7)
    }

    // MARK: Governance actions

    private func proposal(_ fields: String) async throws -> (IagonInsightChainContext, GovActionID) {
        let url = Bundle.module.url(forResource: "nexus/transaction-cbor", withExtension: "json", subdirectory: "data")!
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let txHash = object["txHash"] as! String
        let (context, _) = try await context([
            Ops.GetGovernanceProposals.id: .json("""
                {"success":true,"data":[{"tx_hash":"\(txHash)","cert_index":0,"type":"InfoAction",
                  "deposit":"1000000000",\(fields)}],"pagination":{"limit":100,"offset":0,"hasMore":false}}
                """),
            Ops.GetTxsTxHashCbor.id: .json(#"{"success":true,"data":{"cbor":"\#(object["cbor"] as! String)"}}"#),
        ])
        return (context, GovActionID(transactionID: try TransactionId(from: .string(txHash)), govActionIndex: 0))
    }

    @Test("A concluded status counts without its epoch", arguments: [
        ("ratified", GovActionStatus.ratified), ("enacted", .enacted), ("dropped", .dropped), ("expired", .expired),
    ])
    func concludedStatus(_ status: String, _ expected: GovActionStatus) async throws {
        let (context, id) = try await proposal(
            #""status":"\#(status)","expiration_epoch":680,"ratified_epoch":null,"enacted_epoch":null"#)
        #expect(try await context.openGovActions().isEmpty)
        #expect(try await context.govActionInfo(govActionID: id).status == expected)
    }

    @Test("An active action is open, and so is one without a status or outcome")
    func openStatus() async throws {
        for fields in [#""status":"active","expiration_epoch":680"#, #""expiration_epoch":680"#] {
            let (context, _) = try await proposal(fields)
            #expect(try await context.openGovActions().count == 1)
        }
        let (odd, id) = try await proposal(#""status":"something-new","expiration_epoch":680"#)
        await #expect(throws: CardanoChainError.self) { _ = try await odd.openGovActions() }
        await #expect(throws: CardanoChainError.self) { _ = try await odd.govActionInfo(govActionID: id) }
    }

    // MARK: Evaluation

    @Test("An evaluation that is refused, partial, about other redeemers or negative throws", arguments: [
        #"{"success":false,"error":"script failed"}"#,
        #"{"success":true,"data":[]}"#,
        #"{"success":true,"data":[{"index":0,"purpose":"mint","memory":1,"cpu":2}]}"#,
        #"{"success":true,"data":[{"index":0,"purpose":"mint","memory":1,"cpu":2},{"index":7,"purpose":"spend","memory":1,"cpu":1}]}"#,
        #"{"success":true,"data":[{"index":0,"purpose":"mint","memory":1,"cpu":2},{"index":1,"purpose":"mint","memory":-1700,"cpu":-476468}]}"#,
        #"{"success":true,"data":[{"index":0,"purpose":"mint","memory":1,"cpu":2},{"index":1,"purpose":"mint","memory":3}]}"#,
    ])
    func incompleteEvaluation(_ body: String) async throws {
        let (context, _) = try await context([Ops.PostTxEvaluate.id: .json(body)])
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.evaluateTxCBOR(cbor: transactionCBOR(redeemers: ["mint:0", "mint:1"]))
        }
    }

    // MARK: Protocol parameters

    @Test("Parameters of the epoch before are neither returned nor kept")
    func parametersOfTheirEpoch() async throws {
        let url = Bundle.module.url(forResource: "iagon/parameters", withExtension: "json", subdirectory: "data")!
        let old = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        let oldEpoch = try #require(old.firstMatch(of: /"epoch"\s*:\s*(\d+)/).flatMap { Int($0.1) })
        let new = old.replacing(/"epoch"\s*:\s*\d+/, with: #""epoch":\#(oldEpoch + 1)"#, maxReplacements: 1)
            .replacing(/"min_fee_b"\s*:\s*\d+/, with: #""min_fee_b":200000"#)
        let state = Box((epoch: oldEpoch, parameters: old))
        let (context, _) = try await context { request in
            switch request.operationID {
            case Ops.GetEpochsLatest.id:
                .json(#"{"success":true,"data":{"tip":{"slot":1,"epoch":\#(state.value.epoch),"epoch_slot":1}}}"#)
            case Ops.GetEpochsLatestParameters.id: .json(state.value.parameters)
            default: nil
            }
        }
        let before = try await context.protocolParameters()
        #expect(before.txFeeFixed != 200_000)
        state.value.epoch = oldEpoch + 1
        await #expect(throws: CardanoChainError.self) { _ = try await context.protocolParameters() }
        state.value.parameters = new
        #expect(try await context.protocolParameters().txFeeFixed == 200_000)
    }
}
