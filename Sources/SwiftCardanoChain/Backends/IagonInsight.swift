import BigInt
import Foundation
import OpenAPIRuntime
import OpenAPIURLSession
import SwiftCardanoCore
import SwiftCardanoNetwork
import SwiftIagonInsightAPI

/// A chain context backed by Iagon Insight's own API (`/v1`).
///
/// ```swift
/// let context = try await IagonInsightChainContext(apiKey: "iagi_...", network: .mainnet)
/// ```
///
/// Iagon Insight serves mainnet, preprod and preview. One key works on all three.
///
/// Every query goes through Iagon's native Insight API with the `SwiftIagonInsightAPI`
/// client. Iagon's Insight API has no committee or per-proposal vote routes, no
/// stake distributions (only one pool's or DRep's stake at a time) and no pool
/// operational-certificate counter, so ``govActionVotes(govActionID:)``,
/// ``govActionsAll()``, ``committeeMemberInfo(cold:)``, ``committeeMemberInfo(hot:)``,
/// ``committeeState()``, ``drepStakeDistribution()``, ``spoStakeDistribution()`` and
/// ``kesPeriodInfo(pool:opCert:)`` throw ``CardanoChainError/notImplemented(_:)``.
public actor IagonInsightChainContext: ChainContext {
    nonisolated public var name: String { "Iagon Insight" }
    nonisolated public var type: ContextType { .online }
    nonisolated public var networkId: NetworkId { network.networkId }

    /// The generated Iagon Insight client.
    public let api: IagonInsight
    private let network: SwiftCardanoCore.Network
    private let referenceScripts = ReferenceScripts()

    /// Rows asked for per page of a list.
    static let pageSize = 100
    /// The most pages a list is read for; a longer list throws rather than coming back partial.
    private(set) var maxPages = 1000
    func setMaxPages(_ pages: Int) { maxPages = pages }

    private var _genesis: GenesisParameters?
    private var _protocolParameters: (epoch: Int, value: ProtocolParameters)?

    /// The base URL for `network`.
    public static func baseURL(for network: SwiftCardanoCore.Network) throws -> String {
        try iagonNetwork(network).url().absoluteString
    }

    private static func iagonNetwork(_ network: SwiftCardanoCore.Network) throws -> SwiftIagonInsightAPI.Network {
        switch network {
        case .mainnet: return .mainnet
        case .preprod: return .preprod
        case .preview: return .preview
        default:
            throw CardanoChainError.unsupportedNetwork(
                "Iagon Insight serves mainnet, preprod and preview only, not \(network).")
        }
    }

    /// Creates an Iagon Insight context.
    ///
    /// - Parameters:
    ///   - apiKey: The Iagon Insight key (`iagi_…`). If `nil`, it is read from `environmentVariable`.
    ///   - network: `.mainnet`, `.preprod` or `.preview`.
    ///   - environmentVariable: Defaults to `IAGON_API_KEY`.
    ///   - client: A pre-built generated `Client`, for tests.
    public init(
        apiKey: String? = nil,
        network: SwiftCardanoCore.Network = .mainnet,
        environmentVariable: String? = "IAGON_API_KEY",
        client: SwiftIagonInsightAPI.Client? = nil
    ) async throws {
        let iagonNetwork = try Self.iagonNetwork(network)
        let key = try resolveProviderKey(apiKey, environmentVariable: environmentVariable, provider: "Iagon Insight")
        self.network = network
        self.api = try IagonInsight(
            network: iagonNetwork, apiKey: key, environmentVariable: nil,
            client: client ?? SwiftIagonInsightAPI.Client(
                serverURL: try iagonNetwork.url(),
                transport: URLSessionTransport(),
                middlewares: [
                    RateLimitMiddleware(),
                    HeaderMiddleware(name: .init("Authorization")!, value: "Bearer \(key)"),
                ]
            )
        )
    }

    // MARK: - Helpers

    private func fail(_ what: String, _ response: Any) -> CardanoChainError {
        .operationError("Iagon Insight \(what) failed: \(response)")
    }

    /// Every row of an offset-paged list, until a page says there is no more.
    private func allPages<T>(
        _ what: String,
        _ fetch: (_ limit: Int, _ offset: Int) async throws -> (rows: [T], hasMore: Bool?)
    ) async throws -> [T] {
        var rows: [T] = []
        for page in 0..<max(maxPages, 1) {
            let (batch, hasMore) = try await fetch(Self.pageSize, page * Self.pageSize)
            rows.append(contentsOf: batch)
            if !(hasMore ?? (batch.count == Self.pageSize)) || batch.isEmpty { return rows }
        }
        throw CardanoChainError.operationError(
            "Iagon Insight \(what): more than \(maxPages) pages of \(Self.pageSize); refusing to return a partial list")
    }

    // MARK: - Chain state

    public func genesisParameters() async throws -> GenesisParameters {
        if let cached = _genesis { return cached }
        let response = try await api.client.getGenesis()
        guard case .ok(let ok) = response, let g = try ok.body.json.data else {
            throw fail("genesis", response)
        }
        func int<T: FixedWidthInteger>(_ value: Int?, _ field: String) throws -> T {
            try LedgerValues.integer(LedgerValues.required(value, "Iagon genesis \(field)"), as: T.self, "Iagon genesis \(field)")
        }
        let start = try LedgerValues.required(g.systemStart, "Iagon genesis system_start")
        guard let systemStart = ISO8601DateFormatter().date(from: start) else {
            throw CardanoChainError.valueError("Iagon genesis system_start \(start) is not an ISO 8601 date")
        }
        let genesis = GenesisParameters(
            activeSlotsCoefficient: try LedgerValues.unitInterval(
                double: g.activeSlotsCoefficient, "Iagon genesis active_slots_coefficient"),
            epochLength: try int(g.epochLength, "epoch_length"),
            maxKesEvolutions: try int(g.maxKesEvolutions, "max_kes_evolutions"),
            maxLovelaceSupply: try LedgerValues.integer(
                text: LedgerValues.required(g.maxLovelaceSupply, "Iagon genesis max_lovelace_supply"),
                "Iagon genesis max_lovelace_supply"),
            networkId: network.description,
            networkMagic: try int(g.networkMagic, "network_magic"),
            securityParam: try int(g.securityParam, "security_param"),
            slotLength: Decimal(try LedgerValues.required(g.slotLength, "Iagon genesis slot_length")),
            slotsPerKesPeriod: try int(g.slotsPerKesPeriod, "slots_per_kes_period"),
            systemStart: systemStart,
            updateQuorum: try int(g.updateQuorum, "update_quorum")
        )
        _genesis = genesis
        return genesis
    }

    public func epoch() async throws -> Int {
        let response = try await api.client.getEpochsLatest()
        guard case .ok(let ok) = response, let epoch = try ok.body.json.data?.tip?.epoch else {
            throw fail("latest epoch", response)
        }
        return epoch
    }

    public func era() async throws -> Era? {
        LedgerValues.era(protocolMajor: try await protocolParameters().protocolVersion.major)
    }

    public func lastBlockSlot() async throws -> Int {
        try await chainTip().slot.map { try LedgerValues.integer($0, as: Int.self, "Iagon tip slot") }
            ?? { throw CardanoChainError.valueError("Iagon latest block has no slot") }()
    }

    public func chainTip() async throws -> ChainTip {
        let response = try await api.client.getBlocksLatest()
        guard case .ok(let ok) = response, let block = try ok.body.json.data else {
            throw fail("latest block", response)
        }
        return ChainTip(
            block: try block.blockNo.map { try $0.checked("Iagon tip block_no") },
            epoch: try block.epochNo.map { try $0.checked("Iagon tip epoch_no") },
            era: nil,
            hash: block.hash,
            slot: try block.slotNo.map { try $0.checked("Iagon tip slot_no") },
            slotInEpoch: try block.epochSlot.map { try $0.checked("Iagon tip epoch_slot") },
            slotsToEpochEnd: nil,
            syncProgress: nil
        )
    }

    public func protocolParameters() async throws -> ProtocolParameters {
        let current = try await epoch()
        if let cached = _protocolParameters, cached.epoch == current { return cached.value }
        let value = try await queryProtocolParameters()
        _protocolParameters = (current, value)
        return value
    }

    /// The current protocol parameters, without the cache.
    public func queryProtocolParameters() async throws -> ProtocolParameters {
        let response = try await api.client.getEpochsLatestParameters(query: .init(costModels: true))
        guard case .ok(let ok) = response, let p = try ok.body.json.data?.parameters else {
            throw fail("protocol parameters", response)
        }
        func unit(_ value: Double?, _ field: String) throws -> UnitInterval {
            try LedgerValues.unitInterval(double: value, "Iagon \(field)")
        }
        func nonNegative(_ value: Double?, _ field: String) throws -> NonNegativeInterval {
            try LedgerValues.nonNegativeInterval(double: value, "Iagon \(field)")
        }
        func int<T: FixedWidthInteger>(_ value: Int?, _ field: String) throws -> T {
            try LedgerValues.integer(LedgerValues.required(value, "Iagon \(field)"), as: T.self, "Iagon \(field)")
        }
        // The cost models are the ledger-ordered lists; that order is what the
        // script data hash covers.
        let costModels = try LedgerValues.required(p.costModels, "Iagon cost_models")
        func costModel(_ list: [Int64]?, _ language: String) throws -> [Int64] {
            try LedgerValues.required(list, "Iagon cost_models \(language)")
        }

        return ProtocolParameters(
            collateralPercentage: try int(p.collateralPercent, "collateral_percent"),
            committeeMaxTermLength: try int(p.committeeMaxTermLength, "committee_max_term_length"),
            committeeMinSize: try int(p.committeeMinSize, "committee_min_size"),
            costModels: ProtocolParametersCostModels(
                PlutusV1: try costModel(costModels.plutusV1, "PlutusV1"),
                PlutusV2: try costModel(costModels.plutusV2, "PlutusV2"),
                PlutusV3: try costModel(costModels.plutusV3, "PlutusV3")
            ),
            dRepActivity: try int(p.drepActivity, "drep_activity"),
            dRepDeposit: try int(p.drepDeposit, "drep_deposit"),
            dRepVotingThresholds: DRepVotingThresholds(
                committeeNoConfidence: try unit(p.dvtCommitteeNoConfidence, "dvt_committee_no_confidence"),
                committeeNormal: try unit(p.dvtCommitteeNormal, "dvt_committee_normal"),
                hardForkInitiation: try unit(p.dvtHardForkInitiation, "dvt_hard_fork_initiation"),
                motionNoConfidence: try unit(p.dvtMotionNoConfidence, "dvt_motion_no_confidence"),
                ppEconomicGroup: try unit(p.dvtPPEconomicGroup, "dvt_p_p_economic_group"),
                ppGovGroup: try unit(p.dvtPPGovGroup, "dvt_p_p_gov_group"),
                ppNetworkGroup: try unit(p.dvtPPNetworkGroup, "dvt_p_p_network_group"),
                ppTechnicalGroup: try unit(p.dvtPPTechnicalGroup, "dvt_p_p_technical_group"),
                treasuryWithdrawal: try unit(p.dvtTreasuryWithdrawal, "dvt_treasury_withdrawal"),
                updateToConstitution: try unit(p.dvtUpdateToConstitution, "dvt_update_to_constitution")
            ),
            executionUnitPrices: ExecutionUnitPrices(
                priceMemory: try nonNegative(p.priceMem, "price_mem"),
                priceSteps: try nonNegative(p.priceStep, "price_step")
            ),
            govActionDeposit: try int(p.govActionDeposit, "gov_action_deposit"),
            govActionLifetime: try int(p.govActionLifetime, "gov_action_lifetime"),
            maxBlockBodySize: try int(p.maxBlockSize, "max_block_size"),
            maxBlockExecutionUnits: ProtocolParametersExecutionUnits(
                memory: try int(p.maxBlockExMem, "max_block_ex_mem"),
                steps: try int(p.maxBlockExSteps, "max_block_ex_steps")
            ),
            maxBlockHeaderSize: try int(p.maxBhSize, "max_bh_size"),
            maxCollateralInputs: try int(p.maxCollateralInputs, "max_collateral_inputs"),
            maxTxExecutionUnits: ProtocolParametersExecutionUnits(
                memory: try int(p.maxTxExMem, "max_tx_ex_mem"),
                steps: try int(p.maxTxExSteps, "max_tx_ex_steps")
            ),
            maxTxSize: try int(p.maxTxSize, "max_tx_size"),
            maxValueSize: try int(p.maxValSize, "max_val_size"),
            minFeeRefScriptCostPerByte: try nonNegative(
                p.minFeeRefScriptCostPerByte.map(Double.init), "min_fee_ref_script_cost_per_byte"),
            minPoolCost: try int(p.minPoolCost, "min_pool_cost"),
            monetaryExpansion: try unit(p.monetaryExpandRate, "monetary_expand_rate"),
            poolPledgeInfluence: try nonNegative(p.influence, "influence"),
            poolRetireMaxEpoch: try int(p.maxEpoch, "max_epoch"),
            poolVotingThresholds: ProtocolParametersPoolVotingThresholds(
                committeeNoConfidence: try unit(p.pvtCommitteeNoConfidence, "pvt_committee_no_confidence"),
                committeeNormal: try unit(p.pvtCommitteeNormal, "pvt_committee_normal"),
                hardForkInitiation: try unit(p.pvtHardForkInitiation, "pvt_hard_fork_initiation"),
                motionNoConfidence: try unit(p.pvtMotionNoConfidence, "pvt_motion_no_confidence"),
                ppSecurityGroup: try unit(p.pvtppSecurityGroup, "pvtpp_security_group")
            ),
            protocolVersion: ProtocolParametersProtocolVersion(
                major: try int(p.protocolMajor, "protocol_major"),
                minor: try int(p.protocolMinor, "protocol_minor")
            ),
            stakeAddressDeposit: try int(p.keyDeposit, "key_deposit"),
            stakePoolDeposit: try int(p.poolDeposit, "pool_deposit"),
            stakePoolTargetNum: try int(p.optimalPoolCount, "optimal_pool_count"),
            treasuryCut: try unit(p.treasuryGrowthRate, "treasury_growth_rate"),
            txFeeFixed: try int(p.minFeeB, "min_fee_b"),
            txFeePerByte: try int(p.minFeeA, "min_fee_a"),
            utxoCostPerByte: try int(p.coinsPerUtxoSize, "coins_per_utxo_size")
        )
    }

    public func treasury() async throws -> Coin {
        let response = try await api.client.getNetwork()
        guard case .ok(let ok) = response, let treasury = try ok.body.json.data?.supply?.treasury else {
            throw fail("network supply", response)
        }
        return try LedgerValues.integer(text: treasury, "Iagon treasury")
    }

    // MARK: - UTxOs

    /// An output as Iagon reports it, with what each route calls its fields.
    private struct Output {
        var txHash: String
        var index: Int
        var address: String
        var lovelace: UInt64?
        var assets: [String: UInt64]
        var datumHash: String?
        var datumType: String?
        var inlineDatum: String?
        var scriptHash: String?
    }

    private func utxo(_ o: Output) async throws -> UTxO {
        let what = "Iagon UTxO \(o.txHash)#\(o.index)"
        var multiAsset = MultiAsset([:])
        for (unit, quantity) in o.assets {
            // Units are `policy.assetName`; the asset name may be empty.
            let (policyId, assetName) = try LedgerValues.asset(
                unit: unit.replacingOccurrences(of: ".", with: ""), "\(what) asset unit")
            if multiAsset[policyId] == nil { multiAsset[policyId] = Asset([:]) }
            multiAsset[policyId]?[assetName] = BigInt(quantity)
        }
        let amount = Value(
            coin: BigInt(try LedgerValues.required(o.lovelace, "\(what) lovelace")),
            multiAsset: multiAsset
        )

        var datumHash: DatumHash?
        var datumOption: DatumOption?
        switch o.datumType {
        case "inline":
            let cbor = try LedgerValues.hexBytes(
                LedgerValues.required(o.inlineDatum, "\(what) inline_datum"), "\(what) inline_datum")
            datumOption = DatumOption(datum: try PlutusData.fromCBOR(data: cbor))
        case "hash", nil:
            datumHash = try o.datumHash.map {
                try LedgerValues.hash(hex: $0, as: DatumHash.self, "\(what) datum_hash")
            }
        default:
            throw CardanoChainError.valueError("\(what): unknown datum_type \(o.datumType ?? "")")
        }

        var script: ScriptType?
        if let scriptHash = o.scriptHash {
            script = try await referenceScripts.read([scriptHash]) { try await self.script(hash: $0) }[scriptHash]
        }

        return UTxO(
            input: TransactionInput(
                transactionId: try LedgerValues.hash(hex: o.txHash, as: TransactionId.self, "\(what) tx hash"),
                index: try LedgerValues.integer(o.index, "\(what) output index")
            ),
            output: TransactionOutput(
                address: try Address(from: .string(o.address)),
                amount: amount,
                datumHash: datumHash,
                datumOption: datumOption,
                script: script
            )
        )
    }

    /// A reference script by hash, checked against that hash.
    func script(hash: String) async throws -> ScriptType {
        let info = try await api.client.getScriptsScriptHash(path: .init(scriptHash: hash))
        guard case .ok(let ok) = info, let type = try ok.body.json.data?._type else {
            throw fail("script \(hash)", info)
        }
        let script: ScriptType
        switch type.lowercased() {
        case "timelock", "native":
            let json = try await api.client.getScriptsScriptHashJson(path: .init(scriptHash: hash))
            guard case .ok(let jsonOK) = json, let value = try jsonOK.body.json.data else {
                throw fail("script \(hash) JSON", json)
            }
            let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
            script = .nativeScript(try NativeScript.fromJSON(text))
        case "plutusv1", "plutusv2", "plutusv3":
            let cborResponse = try await api.client.getScriptsScriptHashCbor(path: .init(scriptHash: hash))
            guard case .ok(let cborOK) = cborResponse, let hex = try cborOK.body.json.data?.cbor else {
                throw fail("script \(hash) CBOR", cborResponse)
            }
            let bytes = try LedgerValues.hexBytes(hex, "Iagon script \(hash) CBOR")
            switch type.lowercased() {
            case "plutusv1": script = .plutusV1Script(PlutusV1Script(data: bytes))
            case "plutusv2": script = .plutusV2Script(PlutusV2Script(data: bytes))
            default: script = .plutusV3Script(PlutusV3Script(data: bytes))
            }
        default:
            throw CardanoChainError.valueError("Iagon script \(hash) has unknown type \(type)")
        }
        let actual = try SwiftCardanoCore.scriptHash(script: script).payload.toHex
        guard actual == hash.lowercased() else {
            throw CardanoChainError.valueError("Iagon script hashes to \(actual), not the requested \(hash)")
        }
        return script
    }

    public func utxos(address: Address) async throws -> [UTxO] {
        // An address with many outputs or reference scripts takes many requests.
        try await RateLimitMiddleware.waiting { try await readUTxOs(address: address) }
    }

    private func readUTxOs(address: Address) async throws -> [UTxO] {
        let bech32 = try address.toBech32()
        let rows = try await allPages("UTxOs of \(bech32)") { limit, offset in
            let response = try await api.client.getUtxosAddressAddress(
                path: .init(address: bech32), query: .init(limit: limit, offset: offset, cbor: true))
            guard case .ok(let ok) = response else { throw fail("UTxOs of \(bech32)", response) }
            let body = try ok.body.json
            return (body.data ?? [], body.pagination?.hasMore)
        }
        // Read together here; building each UTxO below then finds its script already kept.
        _ = try await referenceScripts.read(rows.compactMap(\.scriptHash)) { try await self.script(hash: $0) }
        var utxos: [UTxO] = []
        for row in rows {
            utxos.append(try await utxo(Output(
                txHash: try LedgerValues.required(row.transactionId, "Iagon UTxO transaction_id"),
                index: try LedgerValues.required(row.outputIndex, "Iagon UTxO output_index"),
                address: row.address ?? bech32,
                lovelace: row.value?.lovelace,
                assets: row.value?.assets?.additionalProperties ?? [:],
                datumHash: row.datumHash,
                datumType: row.datumType,
                inlineDatum: row.inlineDatum,
                scriptHash: row.scriptHash
            )))
        }
        return utxos
    }

    /// The output `input` names, and whether a later transaction spent it.
    ///
    /// Iagon reports spending only on an address's full output history, so this
    /// reads the transaction's outputs, then that address's outputs from the
    /// transaction's slot on.
    public func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        let txHash = input.transactionId.payload.toHex
        let index = Int(input.index)
        let response = try await api.client.getTxsTxHashUtxos(path: .init(txHash: txHash), query: .init(cbor: true))
        if case .notFound = response { return nil }
        guard case .ok(let ok) = response else { throw fail("UTxOs of transaction \(txHash)", response) }
        guard let row = try ok.body.json.data?.outputs?.first(where: { $0.outputIndex == index }) else {
            return nil
        }
        let address = try LedgerValues.required(row.address, "Iagon output address")
        var utxo = try await utxo(Output(
            txHash: txHash, index: index, address: address,
            lovelace: row.value?.lovelace,
            assets: row.value?.assets?.additionalProperties ?? [:],
            datumHash: row.datumHash, datumType: row.datumType,
            inlineDatum: row.inlineDatum, scriptHash: row.scriptHash
        ))
        if utxo.output.script == nil {
            // Unlike an address's UTxOs, this route says nothing about reference scripts,
            // so the script is read from the transaction itself.
            utxo.output.script = try await scriptInTransaction(input)
        }
        return (utxo, try await isSpent(txHash: txHash, index: index, address: address))
    }

    /// The reference script the output `input` names carries in its transaction's CBOR.
    private func scriptInTransaction(_ input: TransactionInput) async throws -> ScriptType? {
        let what = "Iagon transaction \(input.transactionId)"
        let cbor = try await transactionCBOR(hash: input.transactionId)
        // A Byron transaction starts with its list of inputs (CBOR major type 4) where later
        // ones start with a body map, and its outputs cannot carry a script.
        if let first = cbor.dropFirst().first, first >> 5 == 4 { return nil }
        let body: TransactionBody
        do {
            body = try Transaction.fromCBOR(data: cbor).transactionBody
        } catch {
            throw CardanoChainError.valueError("\(what) does not decode: \(error)")
        }
        guard try body.id.payload == input.transactionId.payload else {
            throw CardanoChainError.valueError("\(what): the transaction sent has another hash")
        }
        let index = Int(input.index)
        // A failed transaction's collateral return comes after its regular outputs.
        guard let output = index < body.outputs.count ? body.outputs[index] : body.collateralReturn else {
            throw CardanoChainError.valueError("\(what) has no output \(index)")
        }
        return output.script
    }

    private func isSpent(txHash: String, index: Int, address: String) async throws -> Bool {
        let txResponse = try await api.client.getTxTxHash(path: .init(txHash: txHash))
        guard case .ok(let txOK) = txResponse, let slot = try txOK.body.json.data?.slotNo else {
            throw fail("transaction \(txHash)", txResponse)
        }
        var cursor: String? = nil
        for _ in 0..<max(maxPages, 1) {
            let response = try await api.client.getOutputsAddressAddress(
                path: .init(address: address),
                query: .init(limit: Self.pageSize, order: .asc, fromSlot: cursor ?? String(slot)))
            guard case .ok(let ok) = response else { throw fail("outputs of \(address)", response) }
            let body = try ok.body.json
            for row in body.data ?? [] where row.txHash == txHash && row.outputIndex == index {
                return row.spentBy != nil
            }
            guard body.pagination?.hasMore == true, let next = body.pagination?.nextCursor else { break }
            cursor = next
        }
        throw CardanoChainError.valueError(
            "Iagon has output \(txHash)#\(index) but not in the output history of \(address)")
    }

    // MARK: - Transactions

    public func transactionCBOR(hash: TransactionId) async throws -> Data {
        let response = try await api.client.getTxsTxHashCbor(path: .init(txHash: hash.payload.toHex))
        guard case .ok(let ok) = response, let cbor = try ok.body.json.data?.cbor else {
            throw fail("transaction \(hash) CBOR", response)
        }
        return try LedgerValues.hexBytes(cbor, "Iagon transaction \(hash) CBOR")
    }

    public func submitTxCBOR(cbor: Data) async throws -> String {
        let response = try await api.client.postTxSubmit(body: .json(.init(tx: cbor.toHex)))
        guard case .ok(let ok) = response, let echoed = try ok.body.json.data?.txHash else {
            throw CardanoChainError.transactionFailed("Iagon Insight submit failed: \(response)")
        }
        return try LedgerValues.submittedTransactionId(echoed: echoed, cbor: cbor, "Iagon submit")
    }

    public func evaluateTxCBOR(cbor: Data) async throws -> [String: ExecutionUnits] {
        let response = try await api.client.postTxEvaluate(body: .json(.init(tx: cbor.toHex)))
        guard case .ok(let ok) = response else {
            throw CardanoChainError.transactionFailed("Iagon Insight evaluation failed: \(response)")
        }
        var units: [String: ExecutionUnits] = [:]
        for entry in try ok.body.json.data ?? [] {
            let what = "Iagon evaluation"
            let key = try LedgerValues.redeemerKey(
                purpose: LedgerValues.required(entry.purpose, "\(what) purpose"),
                index: LedgerValues.required(entry.index, "\(what) index"), what)
            units[key] = ExecutionUnits(
                mem: try LedgerValues.required(entry.memory, "\(what) memory").checked("\(what) memory"),
                steps: try LedgerValues.required(entry.cpu, "\(what) cpu").checked("\(what) cpu")
            )
        }
        return units
    }

    // MARK: - Stake

    public func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        let bech32 = try address.toBech32()
        let response = try await api.client.getAccountsStakeAddress(path: .init(stakeAddress: bech32))
        guard case .ok(let ok) = response, let account = try ok.body.json.data else {
            throw fail("account \(bech32)", response)
        }
        return [
            StakeAddressInfo(
                active: try LedgerValues.required(account.active, "Iagon account active"),
                activeEpoch: try account.activeEpoch.map { try $0.checked("Iagon active_epoch") },
                address: account.stakeAddress ?? bech32,
                rewardAccountBalance: try LedgerValues.integer(
                    text: account.availableRewards ?? "0", "Iagon available_rewards"),
                stakeDelegation: try account.poolId.map { try PoolOperator(from: $0) },
                voteDelegation: try account.drepId.map { try DRep(from: $0) }
            )
        ]
    }

    public func stakePools() async throws -> [PoolOperator] {
        let rows = try await allPages("stake pools") { limit, offset in
            let response = try await api.client.getPools(query: .init(limit: limit, offset: offset))
            guard case .ok(let ok) = response else { throw fail("stake pools", response) }
            let body = try ok.body.json
            return (body.data ?? [], body.pagination?.hasMore)
        }
        return try rows.map { try PoolOperator(from: LedgerValues.required($0.poolId, "Iagon pool_id")) }
    }

    public func stakePoolInfo(poolId: String) async throws -> StakePoolInfo {
        try await stakePoolInfo(poolId: poolId, strict: false)
    }

    public func stakePoolInfo(poolId: String, strict: Bool) async throws -> StakePoolInfo {
        let response = try await api.client.getPoolsPoolId(path: .init(poolId: poolId))
        guard case .ok(let ok) = response, let pool = try ok.body.json.data else {
            throw fail("pool \(poolId)", response)
        }
        let what = "Iagon pool \(poolId)"

        var metadata: PoolMetadata?
        if pool.metadataUrl != nil || pool.metadataHash != nil {
            let url = try LedgerValues.url(LedgerValues.required(pool.metadataUrl, "\(what) metadata_url"), "\(what) metadata_url")
            let hash = PoolMetadataHash(payload: try LedgerValues.hash32(
                hex: LedgerValues.required(pool.metadataHash, "\(what) metadata_hash"), "\(what) metadata_hash"))
            do {
                metadata = try await PoolMetadata.fetch(url: url, poolMetadataHash: hash)
            } catch where !strict {
                metadata = try PoolMetadata(url: url, poolMetadataHash: hash)
            }
        }

        let relays = try (pool.relays ?? []).map { relay in
            try LedgerValues.relay(
                port: relay.port, ipv4: relay.ipv4, ipv6: relay.ipv6,
                dnsName: relay.dns, srvName: relay.dnsSrv, "\(what) relay")
        }

        let rewardAccount = try Address(from: .string(LedgerValues.required(pool.rewardAccount, "\(what) reward_account")))
        let owners: [VerificationKeyHash] = try (pool.owners ?? []).map { owner in
            let address = try Address(from: .string(owner))
            guard case .verificationKeyHash(let vkh) = address.stakingPart else {
                throw CardanoChainError.valueError("\(what) owner \(owner) is not a key stake address")
            }
            return VerificationKeyHash(payload: vkh.payload)
        }

        let params = PoolParams(
            poolOperator: try PoolOperator(from: poolId).poolKeyHash,
            vrfKeyHash: try LedgerValues.hash(
                hex: LedgerValues.required(pool.vrfKeyHash, "\(what) vrf_key_hash"), as: VrfKeyHash.self, "\(what) vrf_key_hash"),
            pledge: try LedgerValues.integer(text: LedgerValues.required(pool.pledge, "\(what) pledge"), "\(what) pledge"),
            cost: try LedgerValues.integer(text: LedgerValues.required(pool.fixedCost, "\(what) fixed_cost"), "\(what) fixed_cost"),
            margin: try LedgerValues.unitInterval(double: pool.margin, "\(what) margin"),
            rewardAccount: RewardAccountHash(payload: rewardAccount.toBytes()),
            poolOwners: .list(owners),
            relays: relays,
            poolMetadata: metadata
        )

        let status: PoolStatus? = switch pool.status {
        case "active": .registered
        case "retiring":
            .retiring(epoch: try LedgerValues.required(pool.retiringEpoch, "\(what) retiring_epoch")
                .checked("\(what) retiring_epoch"))
        case "retired": .retired
        default: nil
        }
        return StakePoolInfo(
            poolParams: params,
            liveStake: try pool.liveStake.map { try LedgerValues.integer(text: $0, "\(what) live_stake") },
            activeStake: try pool.activeStake.map { try LedgerValues.integer(text: $0, "\(what) active_stake") },
            status: status
        )
    }

    // MARK: - Governance

    public func drepInfo(drep: DRep) async throws -> DRepInfo {
        let drepId = try drep.id((.bech32, .cip129))
        let response = try await api.client.getGovernanceDrepsDrepId(path: .init(drepId: drepId))
        if case .notFound = response {
            return DRepInfo(active: false, drep: drep, stake: 0, status: .notRegistered)
        }
        guard case .ok(let ok) = response, let info = try ok.body.json.data else {
            throw fail("DRep \(drepId)", response)
        }
        let what = "Iagon DRep \(drepId)"
        return DRepInfo(
            active: info.active ?? false,
            drep: drep,
            anchor: nil,
            deposit: try info.deposit.map { try LedgerValues.integer(text: $0, "\(what) deposit") },
            stake: try LedgerValues.integer(text: info.votingPower ?? "0", "\(what) voting_power"),
            expiry: try info.activeUntil.map { try $0.checked("\(what) active_until") },
            status: info.deposit == nil ? .retired : .registered
        )
    }

    public func openGovActions() async throws -> [OpenGovAction] {
        let epoch = try LedgerValues.integer(try await self.epoch(), as: UInt64.self, "current epoch")
        let rows = try await allPages("governance proposals") { limit, offset in
            let response = try await api.client.getGovernanceProposals(
                query: .init(limit: limit, offset: offset, order: .desc))
            guard case .ok(let ok) = response else { throw fail("governance proposals", response) }
            let body = try ok.body.json
            return (body.data ?? [], body.pagination?.hasMore)
        }
        return try rows.compactMap { p in
            let what = "Iagon proposal \(p.txHash ?? "?")"
            let expiresAfter: UInt64? = try p.expirationEpoch.map { try $0.checked("\(what) expiration_epoch") }
            let concluded = p.ratifiedEpoch != nil || p.enactedEpoch != nil
                || p.droppedEpoch != nil || p.expiredEpoch != nil
            guard !concluded, OpenGovAction.isOpen(expiresAfter: expiresAfter, in: epoch) else { return nil }
            return OpenGovAction(
                govActionId: GovActionID(
                    transactionID: try LedgerValues.hash(
                        hex: LedgerValues.required(p.txHash, "\(what) tx_hash"), as: TransactionId.self, "\(what) tx_hash"),
                    govActionIndex: try LedgerValues.required(p.certIndex, "\(what) cert_index").checked("\(what) cert_index")
                ),
                type: try Self.govActionCode(LedgerValues.required(p._type, "\(what) type")),
                deposit: try p.deposit.map { try LedgerValues.integer(text: $0, "\(what) deposit") },
                anchor: try LedgerValues.optionalAnchor(url: p.anchorUrl, hash: p.anchorHash, "\(what) anchor"),
                expiresAfter: expiresAfter
            )
        }
    }

    /// The action, from its transaction, with the epochs Iagon's proposal
    /// list gives. Iagon has no route for one proposal, so the list is read
    /// to find it. It gives no epoch the action was proposed in, so
    /// ``GovActionInfo/proposedIn`` is `nil`.
    public func govActionInfo(govActionID: GovActionID) async throws -> GovActionInfo {
        let txHash = govActionID.transactionID.payload.toHex
        let index = Int(govActionID.govActionIndex)
        let rows = try await allPages("governance proposals") { limit, offset in
            let response = try await api.client.getGovernanceProposals(
                query: .init(limit: limit, offset: offset, order: .desc))
            guard case .ok(let ok) = response else { throw fail("governance proposals", response) }
            let body = try ok.body.json
            return (body.data ?? [], body.pagination?.hasMore)
        }
        guard let row = rows.first(where: { $0.txHash?.lowercased() == txHash && $0.certIndex == index }) else {
            throw CardanoChainError.valueError("Governance action \(txHash)#\(index) not found")
        }
        let what = "Iagon proposal \(txHash)#\(index)"
        func epoch(_ value: Int?, _ field: String) throws -> UInt64? {
            try value.map { try $0.checked("\(what) \(field)") }
        }
        let procedure = try LedgerValues.proposal(
            govActionID, inTransaction: try await transactionCBOR(hash: govActionID.transactionID), what)
        return GovActionInfo(
            govActionId: govActionID,
            govAction: procedure.govAction,
            expiresAfter: try epoch(row.expirationEpoch, "expiration_epoch"),
            ratifiedEpoch: try epoch(row.ratifiedEpoch, "ratified_epoch"),
            enactedEpoch: try epoch(row.enactedEpoch, "enacted_epoch"),
            droppedEpoch: try epoch(row.droppedEpoch, "dropped_epoch"),
            expiredEpoch: try epoch(row.expiredEpoch, "expired_epoch")
        )
    }

    static func govActionCode(_ type: String) throws -> GovActionCode {
        switch type {
        case "ParameterChange": .parameterChangeAction
        case "HardForkInitiation": .hardForkInitiationAction
        case "TreasuryWithdrawals": .treasuryWithdrawalsAction
        case "NoConfidence": .noConfidence
        case "NewCommittee": .updateCommittee
        case "NewConstitution": .newConstitution
        case "InfoAction": .infoAction
        default: throw CardanoChainError.valueError("Unknown governance action type \(type)")
        }
    }
}
