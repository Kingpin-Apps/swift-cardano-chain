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
    ///
    /// The client that a context makes limits how deep the JSON of a reply nests, to 64
    /// arrays and objects. A request for the JSON of a script, a datum or metadata throws
    /// when the reply is deeper; in any other reply, such as a list, what is deeper reads as
    /// `null`. A client you pass in has no such limit.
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
                    JSONDepthMiddleware(),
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

    /// One page of a list, as Iagon answers it. No field is certain to be there.
    private struct Page<T> {
        var rows: [T]?
        var success: Bool?
        var hasMore: Bool?
        var total: Int?
    }

    /// Every row of an offset-paged list, until a page says there is no more.
    ///
    /// A list that is visibly incomplete throws: a page without rows, one that is empty but
    /// says there are more, and fewer rows than the total. A page can be shorter than asked
    /// for, so the next one starts after the rows received.
    private func allPages<T>(
        _ what: String,
        _ fetch: (_ limit: Int, _ offset: Int) async throws -> Page<T>
    ) async throws -> [T] {
        var rows: [T] = []
        for _ in 0..<max(maxPages, 1) {
            let page = try await fetch(Self.pageSize, rows.count)
            guard page.success != false, let batch = page.rows else {
                throw CardanoChainError.operationError(
                    "Iagon Insight \(what): the reply at row \(rows.count) has no list")
            }
            rows.append(contentsOf: batch)
            guard page.hasMore ?? (batch.count >= Self.pageSize) else {
                if let total = page.total, rows.count < total {
                    throw CardanoChainError.operationError(
                        "Iagon Insight \(what): the list ended after \(rows.count) of \(total) rows")
                }
                return rows
            }
            guard !batch.isEmpty else {
                throw CardanoChainError.operationError(
                    "Iagon Insight \(what): an empty page at row \(rows.count) says that there are more")
            }
        }
        throw CardanoChainError.operationError(
            "Iagon Insight \(what): more than \(maxPages) pages; refusing to return a partial list")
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
        let latest = try await latestProtocolParameters()
        // The two routes can be a moment apart when an epoch ends. Parameters are kept under
        // the epoch they name, and those of an epoch that is over are not passed on.
        guard latest.epoch >= current else {
            throw CardanoChainError.operationError(
                "Iagon Insight still gives the protocol parameters of epoch \(latest.epoch) in epoch \(current); try again")
        }
        _protocolParameters = latest
        return latest.value
    }

    /// The current protocol parameters, without the cache.
    public func queryProtocolParameters() async throws -> ProtocolParameters {
        try await latestProtocolParameters().value
    }

    private func latestProtocolParameters() async throws -> (epoch: Int, value: ProtocolParameters) {
        let response = try await api.client.getEpochsLatestParameters(query: .init(costModels: true))
        guard case .ok(let ok) = response, let data = try ok.body.json.data, let p = data.parameters else {
            throw fail("protocol parameters", response)
        }
        let epoch = try LedgerValues.required(data.epoch, "Iagon protocol parameters epoch")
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

        let value = ProtocolParameters(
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
        return (epoch, value)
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
    }

    /// The output `o` describes, carrying `script`, which only a caller can have read.
    private func utxo(_ o: Output, script: ScriptType?) throws -> UTxO {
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
            var cbor = try LedgerValues.hexBytes(
                LedgerValues.required(o.inlineDatum, "\(what) inline_datum"), "\(what) inline_datum")
            if let hash = o.datumHash { cbor = try LedgerValues.checkedDatum(cbor, hash: hash, "\(what) datum") }
            datumOption = DatumOption(datum: try PlutusData.fromCBOR(data: cbor))
        case "hash", nil:
            // A row whose fields contradict each other is not one of the two at a guess.
            guard o.inlineDatum == nil else {
                throw CardanoChainError.valueError(
                    "\(what) has an inline_datum but datum_type \(o.datumType ?? "null")")
            }
            guard o.datumHash != nil || o.datumType == nil else {
                throw CardanoChainError.valueError("\(what) has datum_type hash but no datum_hash")
            }
            datumHash = try o.datumHash.map {
                try LedgerValues.hash(hex: $0, as: DatumHash.self, "\(what) datum_hash")
            }
        default:
            throw CardanoChainError.valueError("\(what): unknown datum_type \(o.datumType ?? "")")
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

    /// A Plutus script by hash, checked against that hash. `nil` for a native one, which Iagon
    /// gives only as JSON.
    func plutusScript(hash: String) async throws -> ScriptType? {
        let info = try await api.client.getScriptsScriptHash(path: .init(scriptHash: hash))
        let type: String
        switch info {
        case .ok(let ok): type = try LedgerValues.required(ok.body.json.data?._type, "Iagon script \(hash) type")
        case .notFound: throw fail("script \(hash)", info)
        default: throw NoAnswer(error: fail("script \(hash)", info))
        }
        let script: ScriptType
        switch type.lowercased() {
        case "timelock", "native":
            return nil
        case "plutusv1", "plutusv2", "plutusv3":
            let cborResponse = try await api.client.getScriptsScriptHashCbor(path: .init(scriptHash: hash))
            let hex: String
            switch cborResponse {
            case .ok(let ok): hex = try LedgerValues.required(ok.body.json.data?.cbor, "Iagon script \(hash) CBOR")
            case .notFound: throw fail("script \(hash) CBOR", cborResponse)
            default: throw NoAnswer(error: fail("script \(hash) CBOR", cborResponse))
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
        return try LedgerValues.checkedScript(script, hash: hash, "Iagon script")
    }

    /// A reference script, from the script routes or from the transaction of the output that
    /// carries it.
    private func script(hash: String, of output: TransactionInput) async throws -> ScriptType {
        try await ReferenceScripts.script(
            hash: hash, of: output,
            listed: { try await plutusScript(hash: hash) },
            transactionCBOR: { try await readTransactionCBOR(hash: $0) },
            nativeJSON: {
                let response = try await api.client.getScriptsScriptHashJson(path: .init(scriptHash: hash))
                switch response {
                case .ok(let ok): return try LedgerValues.required(ok.body.json.data, "Iagon script \(hash) JSON")
                case .notFound: throw fail("script \(hash) JSON", response)
                default: throw NoAnswer(error: fail("script \(hash) JSON", response))
                }
            })
    }

    /// Every output at `address`.
    ///
    /// A list longer than one page is read as it stood at one slot, so outputs that arrive or
    /// are spent meanwhile do not change it.
    ///
    /// While the provider answers 429, too many requests, this waits and asks again. When
    /// that does not help, the context stops waiting for 120 seconds. All calls share this:
    /// one made in that time throws at its first 429, until a request succeeds.
    ///
    /// - Throws: ``IncompleteListError`` with the other outputs when a reference script
    ///   cannot be read, neither by its hash nor from its transaction. A request that the
    ///   provider refuses, with any status but 404, throws that error instead.
    public func utxos(address: Address) async throws -> [UTxO] {
        // An address with many outputs or reference scripts takes many requests.
        try await RateLimitMiddleware.waiting { try await readUTxOs(address: address) }
    }

    private func readUTxOs(address: Address) async throws -> [UTxO] {
        let bech32 = try address.toBech32()
        let what = "UTxOs of \(bech32)"
        func page(_ limit: Int, _ offset: Int, atSlot slot: Int?) async throws
            -> Operations.GetUtxosAddressAddress.Output.Ok.Body.JsonPayload
        {
            let response = try await api.client.getUtxosAddressAddress(
                path: .init(address: bech32), query: .init(limit: limit, offset: offset, atSlot: slot, cbor: true))
            guard case .ok(let ok) = response else { throw fail(what, response) }
            return try ok.body.json
        }
        var slot: Int?
        let rows = try await allPages(what) { limit, offset in
            var body = try await page(limit, offset, atSlot: slot)
            if slot == nil, body.pagination?.hasMore ?? ((body.data?.count ?? 0) >= limit) {
                // There is more than one page: read them all, this one again, at one slot.
                let current = try LedgerValues.required(body.lastUpdated?.slotNo, "Iagon \(what) last_updated slot_no")
                slot = current
                body = try await page(limit, offset, atSlot: current)
            }
            return Page(rows: body.data, success: body.success, hasMore: body.pagination?.hasMore)
        }

        let inputs = try rows.map { row in
            TransactionInput(
                transactionId: try LedgerValues.hash(
                    hex: LedgerValues.required(row.transactionId, "Iagon UTxO transaction_id"),
                    as: TransactionId.self, "Iagon UTxO transaction_id"),
                index: try LedgerValues.integer(
                    LedgerValues.required(row.outputIndex, "Iagon UTxO output_index"), "Iagon UTxO output_index"))
        }
        try LedgerValues.unrepeated(inputs, "Iagon \(what)")
        let carriers = Dictionary(
            zip(rows, inputs).compactMap { row, input in row.scriptHash.map { ($0, input) } },
            uniquingKeysWith: { first, _ in first })
        let scripts = try await referenceScripts.readAll(Array(carriers.keys)) { hash in
            try await self.script(
                hash: hash, of: LedgerValues.required(carriers[hash], "output of script \(hash)"))
        }

        var utxos: [UTxO] = []
        var unreadable: [UnreadableItem] = []
        for (row, input) in zip(rows, inputs) {
            try LedgerValues.sameAddress(row.address, as: address, "Iagon UTxO \(input) address")
            if let failure = row.scriptHash.flatMap({ scripts.unreadable[$0] }) {
                unreadable.append(UnreadableItem(id: "\(input)", reason: failure.description))
                continue
            }
            utxos.append(try utxo(
                Output(
                    txHash: input.transactionId.payload.toHex, index: Int(input.index), address: bech32,
                    lovelace: row.value?.lovelace,
                    assets: row.value?.assets?.additionalProperties ?? [:],
                    datumHash: row.datumHash,
                    datumType: row.datumType,
                    inlineDatum: row.inlineDatum),
                script: row.scriptHash.map {
                    try LedgerValues.required(scripts.scripts[$0], "Iagon reference script \($0)")
                }))
        }
        guard unreadable.isEmpty else {
            throw IncompleteListError(list: "Iagon \(what)", readable: utxos, unreadable: unreadable)
        }
        return utxos
    }

    /// The output `input` names, and whether a later transaction spent it.
    ///
    /// Iagon reports spending only on an address's full output history, so this
    /// reads the transaction's outputs, then that address's outputs from the
    /// transaction's slot on. The output is checked against the bytes of the
    /// transaction, which `input` names by their hash. A Byron transaction's bytes
    /// are not read, so its output is as Iagon's list gives it.
    public func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        let txHash = input.transactionId.payload.toHex
        let index = Int(input.index)
        let response = try await api.client.getTxsTxHashUtxos(path: .init(txHash: txHash), query: .init(cbor: true))
        if case .notFound = response { return nil }
        guard case .ok(let ok) = response else { throw fail("UTxOs of transaction \(txHash)", response) }
        let what = "Iagon output \(txHash)#\(index)"
        let body = try ok.body.json
        guard body.success != false, let data = body.data else { throw fail("UTxOs of transaction \(txHash)", response) }
        // The id can be left out here: the transaction's bytes settle what the row is about.
        if let hash = data.hash {
            try LedgerValues.same(
                LedgerValues.hash(hex: hash, as: TransactionId.self, "\(what) hash"), as: input.transactionId,
                "\(what) hash")
        }
        let outputs = try LedgerValues.required(data.outputs, "Iagon outputs of transaction \(txHash)")
        guard let row = outputs.first(where: { $0.outputIndex == index }) else { return nil }
        let address = try LedgerValues.required(row.address, "\(what) address")
        var utxo = try utxo(
            Output(
                txHash: txHash, index: index, address: address,
                lovelace: row.value?.lovelace,
                assets: row.value?.assets?.additionalProperties ?? [:],
                datumHash: row.datumHash, datumType: row.datumType,
                inlineDatum: row.inlineDatum),
            script: nil)

        let cbor = try await transactionCBOR(hash: input.transactionId)
        // A Byron transaction starts with its list of inputs (CBOR major type 4) where later
        // ones start with a body map. Only a Byron output comes from one, and it has neither
        // a datum nor a script.
        if let first = cbor.dropFirst().first, first >> 5 == 4 {
            guard utxo.output.address.byronAddress != nil, row.scriptHash == nil,
                  utxo.output.datumHash == nil, utxo.output.datumOption == nil
            else {
                throw CardanoChainError.valueError("\(what): the transaction sent is a Byron one, the output is not")
            }
        } else {
            guard let written = try LedgerValues.output(input, inTransaction: cbor, "Iagon transaction \(txHash)") else {
                throw CardanoChainError.valueError("\(what) is not in the transaction")
            }
            try Self.check(utxo.output, inlineDatum: row.inlineDatum, against: written, what)
            // As written: the list can leave out the script, and a datum's bytes are its hash.
            if case .data = written.datumOption?.datum { utxo.output.datumOption = written.datumOption }
            utxo.output.script = written.script
            if let hash = row.scriptHash {
                _ = try LedgerValues.checkedScript(
                    LedgerValues.required(written.script, "\(what) script"), hash: hash, "\(what) script")
            }
        }
        return (utxo, try await isSpent(txHash: txHash, index: index, address: address))
    }

    /// Checks the output a list gives against the same output in its transaction.
    ///
    /// - Parameter inlineDatum: The listed inline datum in hex. A datum has the hash of the
    ///   bytes it was written in, which `listed` holds decoded and would write its own way.
    private static func check(
        _ listed: TransactionOutput, inlineDatum: String?, against written: TransactionOutput, _ what: String
    ) throws {
        func datum(_ output: TransactionOutput, bytes: Data? = nil) throws -> (inline: Bool, hash: DatumHash)? {
            if let hash = output.datumHash { return (false, hash) }
            switch output.datumOption?.datum {
            case .datumHash(let hash): return (false, hash)
            case .data:
                if let bytes { return (true, try RawPlutusData.fromCBOR(data: bytes).hash()) }
                return try output.datumOption?.inlineDatumHash().map { (true, $0) }
            case nil: return nil
            }
        }
        func differs(_ field: String) -> CardanoChainError {
            .valueError("\(what): the \(field) listed is not the one in the transaction")
        }
        guard listed.address == written.address else { throw differs("address") }
        guard listed.amount == written.amount else { throw differs("amount") }
        let bytes = try inlineDatum.map { try LedgerValues.hexBytes($0, "\(what) inline_datum") }
        let (one, other) = (try datum(listed, bytes: bytes), try datum(written))
        guard one?.inline == other?.inline, one?.hash == other?.hash else { throw differs("datum") }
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
            for row in try LedgerValues.required(body.data, "Iagon outputs of \(address)")
            where row.txHash?.lowercased() == txHash && row.outputIndex == index {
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
        try await NoAnswer.unwrapped { try await readTransactionCBOR(hash: hash) }
    }

    /// ``transactionCBOR(hash:)`` that throws ``NoAnswer`` for a request refused.
    private func readTransactionCBOR(hash: TransactionId) async throws -> Data {
        let response = try await api.client.getTxsTxHashCbor(path: .init(txHash: hash.payload.toHex))
        let cbor: String
        switch response {
        case .ok(let ok): cbor = try LedgerValues.required(ok.body.json.data?.cbor, "Iagon transaction \(hash) CBOR")
        case .notFound: throw fail("transaction \(hash) CBOR", response)
        default: throw NoAnswer(error: fail("transaction \(hash) CBOR", response))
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
        let body = try ok.body.json
        guard body.success != false else {
            throw CardanoChainError.transactionFailed("Iagon Insight evaluation failed: \(response)")
        }
        let what = "Iagon evaluation"
        return try LedgerValues.completeEvaluation(
            LedgerValues.required(body.data, "\(what) data").map { entry in
                let key = try LedgerValues.redeemerKey(
                    purpose: LedgerValues.required(entry.purpose, "\(what) purpose"),
                    index: LedgerValues.required(entry.index, "\(what) index"), what)
                return (key, try LedgerValues.executionUnits(mem: entry.memory, steps: entry.cpu, "\(what) \(key)"))
            },
            of: cbor, what)
    }

    // MARK: - Stake

    public func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        let bech32 = try address.toBech32()
        let response = try await api.client.getAccountsStakeAddress(path: .init(stakeAddress: bech32))
        guard case .ok(let ok) = response, let account = try ok.body.json.data else {
            throw fail("account \(bech32)", response)
        }
        try LedgerValues.sameAddress(account.stakeAddress, as: address, "Iagon account stake_address")
        return [
            StakeAddressInfo(
                active: try LedgerValues.required(account.active, "Iagon account active"),
                activeEpoch: try account.activeEpoch.map { try $0.checked("Iagon active_epoch") },
                address: bech32,
                rewardAccountBalance: try LedgerValues.integer(
                    text: LedgerValues.required(account.availableRewards, "Iagon available_rewards"),
                    "Iagon available_rewards"),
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
            return Page(
                rows: body.data, success: body.success, hasMore: body.pagination?.hasMore,
                total: body.pagination?.total)
        }
        let ids = try rows.map { try LedgerValues.required($0.poolId, "Iagon pool_id") }
        try LedgerValues.unrepeated(ids, "Iagon stake pools")
        return try ids.map { try PoolOperator(from: $0) }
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
        try LedgerValues.samePool(pool.poolId, as: poolId, "\(what) pool_id")

        var metadata: PoolMetadata?
        if pool.metadataUrl != nil || pool.metadataHash != nil {
            let url = try LedgerValues.url(LedgerValues.required(pool.metadataUrl, "\(what) metadata_url"), "\(what) metadata_url")
            let hash = try LedgerValues.poolMetadataHash(
                hex: LedgerValues.required(pool.metadataHash, "\(what) metadata_hash"), "\(what) metadata_hash")
            metadata = try await PoolMetadataDownload.metadata(url: url, hash: hash, strict: strict)
        }

        let relays = try LedgerValues.required(pool.relays, "\(what) relays").map { relay in
            try LedgerValues.relay(
                port: relay.port, ipv4: relay.ipv4, ipv6: relay.ipv6,
                dnsName: relay.dns, srvName: relay.dnsSrv, "\(what) relay")
        }

        let rewardAccount = try Address(from: .string(LedgerValues.required(pool.rewardAccount, "\(what) reward_account")))
        let owners: [VerificationKeyHash] = try LedgerValues.required(pool.owners, "\(what) owners").map { owner in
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
        case nil: nil
        case let other?: throw CardanoChainError.valueError("\(what) has unknown status \(other)")
        }
        return StakePoolInfo(
            poolParams: params,
            liveStake: try pool.liveStake.map { try LedgerValues.integer(text: $0, "\(what) live_stake") },
            activeStake: try pool.activeStake.map { try LedgerValues.integer(text: $0, "\(what) active_stake") },
            status: status
        )
    }

    // MARK: - Governance

    /// What Iagon knows about a DRep.
    ///
    /// Its stake is 0 when Iagon gives neither a voting power nor the epoch of one, as for a
    /// DRep newer than the last stake distribution.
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
        try Self.checkIdentity(of: info.drepId, hex: info.hex, hasScript: info.hasScript, as: drep, what)
        let active = try LedgerValues.required(info.active, "\(what) active")
        // The deposit is held while a DRep is registered. Iagon also leaves it out for some
        // DReps without saying why, so on its own that is no retirement.
        let status: DRepStatus? = info.deposit != nil ? .registered : active ? nil : .retired
        // Both are null for a DRep that no stake distribution has yet, such as a new one. An
        // epoch without its voting power is a reply that lost something. The client's types do
        // not tell a field that is null from one that is absent, so a reply without either
        // field reads as 0 too.
        let stake: Coin = info.votingPower == nil && info.votingPowerEpoch == nil
            ? 0
            : try LedgerValues.integer(
                text: LedgerValues.required(info.votingPower, "\(what) voting_power"), "\(what) voting_power")
        return DRepInfo(
            active: active,
            drep: drep,
            anchor: nil,
            deposit: try info.deposit.map { try LedgerValues.integer(text: $0, "\(what) deposit") },
            stake: stake,
            expiry: try info.activeUntil.map { try $0.checked("\(what) active_until") },
            status: status
        )
    }

    /// Checks that a DRep record is about `drep`. The id's text does not say for certain
    /// whether it is a key or a script, so the hash and the script flag beside it are read.
    private static func checkIdentity(
        of id: String?, hex: String?, hasScript: Bool?, as drep: DRep, _ what: String
    ) throws {
        switch drep.credential {
        case .verificationKeyHash, .scriptHash:
            let credential = try LedgerValues.credential(
                isScript: LedgerValues.required(hasScript, "\(what) has_script"),
                hex: LedgerValues.required(hex, "\(what) hex"), "\(what) hex")
            let named: DRepType = switch credential {
            case .verificationKeyHash(let hash): .verificationKeyHash(hash)
            case .scriptHash(let hash): .scriptHash(hash)
            }
            try LedgerValues.same(named, as: drep.credential, "\(what) hex")
        case .alwaysAbstain, .alwaysNoConfidence:
            try LedgerValues.same(id.map { try DRep(from: $0).credential }, as: drep.credential, "\(what) drep_id")
        }
    }

    /// The status Iagon's proposal list reports. `nil` for an open action, and for a row
    /// without a status: its outcome epochs then say what became of it.
    static func reportedStatus(_ status: String?, _ what: String) throws -> GovActionStatus? {
        switch status?.lowercased() {
        case nil, "active": nil
        case "ratified": .ratified
        case "enacted": .enacted
        case "dropped": .dropped
        case "expired": .expired
        case let other?: throw CardanoChainError.valueError("\(what) has unknown status \(other)")
        }
    }

    /// Every row of Iagon's proposal list.
    private func proposals() async throws -> [Operations.GetGovernanceProposals.Output.Ok.Body.JsonPayload.DataPayloadPayload] {
        let rows = try await allPages("governance proposals") { limit, offset in
            let response = try await api.client.getGovernanceProposals(
                query: .init(limit: limit, offset: offset, order: .desc))
            guard case .ok(let ok) = response else { throw fail("governance proposals", response) }
            let body = try ok.body.json
            return Page(
                rows: body.data, success: body.success, hasMore: body.pagination?.hasMore,
                total: body.pagination?.total)
        }
        try LedgerValues.unrepeated(
            rows.map { "\($0.txHash?.lowercased() ?? "?")#\($0.certIndex ?? -1)" }, "Iagon governance proposals")
        return rows
    }

    public func openGovActions() async throws -> [OpenGovAction] {
        let epoch = try LedgerValues.integer(try await self.epoch(), as: UInt64.self, "current epoch")
        let rows = try await proposals()
        return try rows.compactMap { p in
            let what = "Iagon proposal \(p.txHash ?? "?")"
            let expiresAfter: UInt64? = try p.expirationEpoch.map { try $0.checked("\(what) expiration_epoch") }
            let concluded = try Self.reportedStatus(p.status, what) != nil || p.ratifiedEpoch != nil || p.enactedEpoch != nil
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
        let rows = try await proposals()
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
            expiredEpoch: try epoch(row.expiredEpoch, "expired_epoch"),
            reportedStatus: try Self.reportedStatus(row.status, what)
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
