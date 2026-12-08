import BigInt
import Foundation
import OpenAPIRuntime
import SwiftCardanoCore
import SwiftCardanoNetwork
import SwiftNexusAPI

/// A chain context backed by the Nexus API by Gero.
///
/// ```swift
/// let context = try await NexusChainContext(apiKey: "nxs_...", network: .preprod)
/// ```
///
/// Each Nexus key belongs to one network. Every request names the context's
/// network, so a key for another network fails with Nexus's 400 Network
/// Mismatch instead of answering for the wrong chain. With no `apiKey`, the key
/// is read from `NEXUS_API_KEY` (mainnet), `NEXUS_API_KEY_PREPROD` or
/// `NEXUS_API_KEY_PREVIEW`.
///
/// Every query goes through Nexus's own API with the `SwiftNexusAPI` client.
/// Nexus has no treasury route, no proposal procedure, no committee hot-key
/// lookup, no ledger stake distributions and no KES period state, so
/// ``treasury()``, ``govActionInfo(govActionID:)``, ``govActionVotes(govActionID:)``,
/// ``govActionsAll()``, ``committeeMemberInfo(cold:)``, ``committeeMemberInfo(hot:)``,
/// ``committeeState()``, ``drepStakeDistribution()``, ``spoStakeDistribution()``
/// and ``kesPeriodInfo(pool:opCert:)`` throw ``CardanoChainError/notImplemented(_:)``.
public actor NexusChainContext: ChainContext {
    nonisolated public var name: String { "Nexus" }
    nonisolated public var type: ContextType { .online }
    nonisolated public var networkId: NetworkId { network.networkId }

    /// The generated Nexus client.
    public let api: Nexus
    private let network: SwiftCardanoCore.Network

    /// Rows asked for per page of a list.
    static let pageSize = 100
    /// The most pages a list is read for; a longer list throws rather than coming back partial.
    private(set) var maxPages = 1000
    func setMaxPages(_ pages: Int) { maxPages = pages }

    private var _genesis: GenesisParameters?
    private var _protocolParameters: (epoch: Int, value: ProtocolParameters)?

    /// The base URL; Nexus serves every network from one host.
    public static func baseURL(for network: SwiftCardanoCore.Network) throws -> String {
        try nexusNetwork(network).url().absoluteString
    }

    static func nexusNetwork(_ network: SwiftCardanoCore.Network) throws -> SwiftNexusAPI.Network {
        switch network {
        case .mainnet: return .mainnet
        case .preprod: return .preprod
        case .preview: return .preview
        default:
            throw CardanoChainError.unsupportedNetwork(
                "Nexus serves mainnet, preprod and preview only, not \(network).")
        }
    }

    /// Creates a Nexus context.
    ///
    /// - Parameters:
    ///   - apiKey: The Nexus key (`nxs_…`) for `network`. If `nil`, it is read from `environmentVariable`.
    ///   - network: `.mainnet`, `.preprod` or `.preview`.
    ///   - environmentVariable: Defaults to the network's own variable: `NEXUS_API_KEY`,
    ///     `NEXUS_API_KEY_PREPROD` or `NEXUS_API_KEY_PREVIEW`.
    ///   - client: A pre-built generated `Client`, for tests.
    public init(
        apiKey: String? = nil,
        network: SwiftCardanoCore.Network = .mainnet,
        environmentVariable: String? = nil,
        client: SwiftNexusAPI.Client? = nil
    ) async throws {
        let nexusNetwork = try Self.nexusNetwork(network)
        let key = try resolveProviderKey(
            apiKey, environmentVariable: environmentVariable ?? nexusNetwork.defaultEnvironmentVariable,
            provider: "Nexus")
        self.network = network
        self.api = try Nexus(network: nexusNetwork, apiKey: key, environmentVariable: nil, client: client)
    }

    // MARK: - Helpers

    private func fail(_ what: String, _ response: Any) -> CardanoChainError {
        .operationError("Nexus \(what) failed: \(response)")
    }

    /// The `network` query value of any route: each route has its own generated type.
    private func net<T: RawRepresentable>() -> T where T.RawValue == String {
        T(rawValue: api.network.rawValue)!
    }

    /// Every row of a page-numbered list (pages count from 1), until a short page.
    private func allPages<T>(
        _ what: String,
        _ fetch: (_ page: Int32, _ pageSize: Int32) async throws -> [T]
    ) async throws -> [T] {
        var rows: [T] = []
        for page in 1...max(maxPages, 1) {
            let batch = try await fetch(Int32(page), Int32(Self.pageSize))
            rows.append(contentsOf: batch)
            if batch.count < Self.pageSize { return rows }
        }
        throw CardanoChainError.operationError(
            "Nexus \(what): more than \(maxPages) pages of \(Self.pageSize); refusing to return a partial list")
    }

    /// A hash Nexus sometimes sends with Postgres's `\x` bytea prefix.
    static func hex(_ text: String) -> String {
        text.hasPrefix("\\x") ? String(text.dropFirst(2)) : text
    }

    // MARK: - Chain state

    public func genesisParameters() async throws -> GenesisParameters {
        if let cached = _genesis { return cached }
        let response = try await api.client.getNetworkInfo(query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("network info", response) }
        let g = try ok.body.json
        func int<T: FixedWidthInteger>(_ value: Int32?, _ field: String) throws -> T {
            try LedgerValues.integer(LedgerValues.required(value, "Nexus \(field)"), as: T.self, "Nexus \(field)")
        }
        let start = try LedgerValues.required(g.systemStart, "Nexus systemStart")
        let genesis = GenesisParameters(
            activeSlotsCoefficient: try LedgerValues.unitInterval(
                double: g.activeSlotsCoefficient, "Nexus activeSlotsCoefficient"),
            epochLength: try int(g.epochLength, "epochLength"),
            maxKesEvolutions: try int(g.maxKesEvolutions, "maxKesEvolutions"),
            maxLovelaceSupply: try LedgerValues.integer(
                text: LedgerValues.required(g.maxLovelaceSupply, "Nexus maxLovelaceSupply"), "Nexus maxLovelaceSupply"),
            networkId: network.description,
            networkMagic: try int(g.networkMagic, "networkMagic"),
            securityParam: try int(g.securityParam, "securityParam"),
            slotLength: try LedgerValues.decimal(
                LedgerValues.required(g.slotLength, "Nexus slotLength"), "Nexus slotLength"),
            slotsPerKesPeriod: try int(g.slotsPerKesPeriod, "slotsPerKesPeriod"),
            systemStart: Date(timeIntervalSince1970: TimeInterval(start)),
            updateQuorum: try int(g.updateQuorum, "updateQuorum")
        )
        _genesis = genesis
        return genesis
    }

    public func epoch() async throws -> Int {
        let response = try await api.client.getLatestEpoch(query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("latest epoch", response) }
        return Int(try ok.body.json.epoch)
    }

    public func era() async throws -> Era? {
        LedgerValues.era(protocolMajor: try await protocolParameters().protocolVersion.major)
    }

    public func lastBlockSlot() async throws -> Int {
        guard let slot = try await chainTip().slot else {
            throw CardanoChainError.valueError("Nexus latest block has no slot")
        }
        return try LedgerValues.integer(slot, as: Int.self, "Nexus tip slot")
    }

    public func chainTip() async throws -> ChainTip {
        let response = try await api.client.getLatestBlock(query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("latest block", response) }
        let block = try ok.body.json
        return ChainTip(
            block: try block.height.map { try $0.checked("Nexus tip height") },
            epoch: try block.epoch.map { try $0.checked("Nexus tip epoch") },
            era: nil,
            hash: block.hash,
            slot: try block.slot.map { try $0.checked("Nexus tip slot") },
            slotInEpoch: try block.epochSlot.map { try $0.checked("Nexus tip epoch_slot") },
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
        let response = try await api.client.getLatestEpochParameters(query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("protocol parameters", response) }
        let p = try ok.body.json
        func unit(_ value: Double?, _ field: String) throws -> UnitInterval {
            try LedgerValues.unitInterval(double: value, "Nexus \(field)")
        }
        func nonNegative(_ value: Double?, _ field: String) throws -> NonNegativeInterval {
            try LedgerValues.nonNegativeInterval(double: value, "Nexus \(field)")
        }
        func int<T: FixedWidthInteger, S: BinaryInteger>(_ value: S?, _ field: String) throws -> T {
            try LedgerValues.integer(LedgerValues.required(value, "Nexus \(field)"), as: T.self, "Nexus \(field)")
        }
        func int<T: FixedWidthInteger>(text value: String?, _ field: String) throws -> T {
            try LedgerValues.integer(text: LedgerValues.required(value, "Nexus \(field)"), as: T.self, "Nexus \(field)")
        }
        func whole<T: FixedWidthInteger>(_ value: Double?, _ field: String) throws -> T {
            try LedgerValues.integer(LedgerValues.required(value, "Nexus \(field)"), as: T.self, "Nexus \(field)")
        }
        // `costModelsRaw` holds the ledger-ordered lists the script data hash
        // covers; `costModels` is the same keyed by parameter index.
        let costModels = try LedgerValues.required(p.costModelsRaw?.additionalProperties, "Nexus costModelsRaw")
        func costModel(_ language: String) throws -> [Int64] {
            try LedgerValues.required(costModels[language], "Nexus costModelsRaw \(language)")
        }

        return ProtocolParameters(
            collateralPercentage: try whole(p.collateralPercent, "collateralPercent"),
            committeeMaxTermLength: try int(p.committeeMaxTermLength, "committeeMaxTermLength"),
            committeeMinSize: try int(p.committeeMinSize, "committeeMinSize"),
            costModels: ProtocolParametersCostModels(
                PlutusV1: try costModel("PlutusV1"),
                PlutusV2: try costModel("PlutusV2"),
                PlutusV3: try costModel("PlutusV3")
            ),
            dRepActivity: try int(p.drepActivity, "drepActivity"),
            dRepDeposit: try int(p.drepDeposit, "drepDeposit"),
            dRepVotingThresholds: DRepVotingThresholds(
                committeeNoConfidence: try unit(p.dvtCommitteeNoConfidence, "dvtCommitteeNoConfidence"),
                committeeNormal: try unit(p.dvtCommitteeNormal, "dvtCommitteeNormal"),
                hardForkInitiation: try unit(p.dvtHardForkInitiation, "dvtHardForkInitiation"),
                motionNoConfidence: try unit(p.dvtMotionNoConfidence, "dvtMotionNoConfidence"),
                ppEconomicGroup: try unit(p.dvtPPEconomicGroup, "dvtPPEconomicGroup"),
                ppGovGroup: try unit(p.dvtPPGovGroup, "dvtPPGovGroup"),
                ppNetworkGroup: try unit(p.dvtPPNetworkGroup, "dvtPPNetworkGroup"),
                ppTechnicalGroup: try unit(p.dvtPPTechnicalGroup, "dvtPPTechnicalGroup"),
                treasuryWithdrawal: try unit(p.dvtTreasuryWithdrawal, "dvtTreasuryWithdrawal"),
                updateToConstitution: try unit(p.dvtUpdateToConstitution, "dvtUpdateToConstitution")
            ),
            executionUnitPrices: ExecutionUnitPrices(
                priceMemory: try nonNegative(p.priceMem, "priceMem"),
                priceSteps: try nonNegative(p.priceStep, "priceStep")
            ),
            govActionDeposit: try int(p.govActionDeposit, "govActionDeposit"),
            govActionLifetime: try int(p.govActionLifetime, "govActionLifetime"),
            maxBlockBodySize: try int(p.maxBlockSize, "maxBlockSize"),
            maxBlockExecutionUnits: ProtocolParametersExecutionUnits(
                memory: try int(text: p.maxBlockExMem, "maxBlockExMem"),
                steps: try int(text: p.maxBlockExSteps, "maxBlockExSteps")
            ),
            maxBlockHeaderSize: try int(p.maxBlockHeaderSize, "maxBlockHeaderSize"),
            maxCollateralInputs: try int(p.maxCollateralInputs, "maxCollateralInputs"),
            maxTxExecutionUnits: ProtocolParametersExecutionUnits(
                memory: try int(text: p.maxTxExMem, "maxTxExMem"),
                steps: try int(text: p.maxTxExSteps, "maxTxExSteps")
            ),
            maxTxSize: try int(p.maxTxSize, "maxTxSize"),
            maxValueSize: try int(text: p.maxValSize, "maxValSize"),
            minFeeRefScriptCostPerByte: try nonNegative(p.minFeeRefScriptCostPerByte, "minFeeRefScriptCostPerByte"),
            minPoolCost: try int(text: p.minPoolCost, "minPoolCost"),
            monetaryExpansion: try unit(p.rho, "rho"),
            poolPledgeInfluence: try nonNegative(p.a0, "a0"),
            poolRetireMaxEpoch: try int(p.emax, "emax"),
            poolVotingThresholds: ProtocolParametersPoolVotingThresholds(
                committeeNoConfidence: try unit(p.pvtCommitteeNoConfidence, "pvtCommitteeNoConfidence"),
                committeeNormal: try unit(p.pvtCommitteeNormal, "pvtCommitteeNormal"),
                hardForkInitiation: try unit(p.pvtHardForkInitiation, "pvtHardForkInitiation"),
                motionNoConfidence: try unit(p.pvtMotionNoConfidence, "pvtMotionNoConfidence"),
                ppSecurityGroup: try unit(p.pvtPPSecurityGroup, "pvtPPSecurityGroup")
            ),
            protocolVersion: ProtocolParametersProtocolVersion(
                major: try int(p.protocolMajorVer, "protocolMajorVer"),
                minor: try int(p.protocolMinorVer, "protocolMinorVer")
            ),
            stakeAddressDeposit: try int(text: p.keyDeposit, "keyDeposit"),
            stakePoolDeposit: try int(text: p.poolDeposit, "poolDeposit"),
            stakePoolTargetNum: try int(p.nopt, "nopt"),
            treasuryCut: try unit(p.tau, "tau"),
            txFeeFixed: try int(p.minFeeB, "minFeeB"),
            txFeePerByte: try int(p.minFeeA, "minFeeA"),
            utxoCostPerByte: try int(text: p.coinsPerUtxoSize, "coinsPerUtxoSize")
        )
    }

    // MARK: - UTxOs

    public func utxos(address: Address) async throws -> [UTxO] {
        let bech32 = try address.toBech32()
        let rows = try await allPages("UTxOs of \(bech32)") { page, pageSize in
            let response = try await api.client.getUtxosByAddress(
                path: .init(address: bech32), query: .init(network: net(), page: page, pageSize: pageSize))
            guard case .ok(let ok) = response else { throw fail("UTxOs of \(bech32)", response) }
            return try ok.body.json
        }
        return try rows.map { row in
            let txHash = try LedgerValues.required(row.txHash, "Nexus UTxO txHash")
            let index = try LedgerValues.required(row.txIndex, "Nexus UTxO txIndex")
            let what = "Nexus UTxO \(txHash)#\(index)"
            // `cborHex` is the whole `[input, output]` pair as the ledger encodes it.
            let utxo = try UTxO.fromCBOR(data: LedgerValues.hexBytes(
                LedgerValues.required(row.cborHex, "\(what) cborHex"), "\(what) cborHex"))
            guard utxo.input.transactionId.payload.toHex == txHash.lowercased(), Int32(utxo.input.index) == index else {
                throw CardanoChainError.valueError("\(what): cborHex is for \(utxo.input)")
            }
            return utxo
        }
    }

    /// The output `input` names, and whether a later transaction spent it.
    public func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        let txHash = input.transactionId.payload.toHex
        let index = try LedgerValues.integer(input.index, as: Int32.self, "output index")
        let response = try await api.client.getUtxos(
            query: .init(network: net()), body: .json([.init(txHash: txHash, outputIndex: index)]))
        if case .notFound = response { return nil }
        guard case .ok(let ok) = response else { throw fail("UTxO \(txHash)#\(index)", response) }
        guard let row = try ok.body.json.first(where: { $0.txHash == txHash && $0.outputIndex == index }) else {
            return nil
        }
        let what = "Nexus UTxO \(txHash)#\(index)"

        var coin = BigInt(0)
        var multiAsset = MultiAsset([:])
        for amount in row.amounts ?? [] {
            let unit = try LedgerValues.required(amount.unit, "\(what) amount unit")
            let quantity = try LedgerValues.bigInt(
                text: LedgerValues.required(amount.quantity, "\(what) \(unit) quantity"), "\(what) \(unit) quantity")
            if unit == "lovelace" {
                coin = quantity
                continue
            }
            let (policyId, assetName) = try LedgerValues.asset(unit: unit, "\(what) asset unit")
            if multiAsset[policyId] == nil { multiAsset[policyId] = Asset([:]) }
            multiAsset[policyId]?[assetName] = quantity
        }

        var datumHash: DatumHash?
        var datumOption: DatumOption?
        if let inline = row.inlineDatum {
            datumOption = DatumOption(datum: try PlutusData.fromCBOR(
                data: LedgerValues.hexBytes(inline, "\(what) inline_datum")))
        } else if let hash = row.dataHash {
            datumHash = try LedgerValues.hash(hex: hash, as: DatumHash.self, "\(what) data_hash")
        }

        var script: ScriptType?
        if let scriptHash = row.referenceScriptHash {
            script = try await self.script(hash: scriptHash)
        }

        let utxo = UTxO(
            input: input,
            output: TransactionOutput(
                address: try Address(from: .string(LedgerValues.required(row.ownerAddr, "\(what) owner_addr"))),
                amount: Value(coin: coin, multiAsset: multiAsset),
                datumHash: datumHash,
                datumOption: datumOption,
                script: script
            )
        )
        return (utxo, try LedgerValues.required(row.spent, "\(what) spent"))
    }

    /// A reference script by hash, checked against that hash.
    func script(hash: String) async throws -> ScriptType {
        let response = try await api.client.getScriptByHash(path: .init(scriptHash: hash), query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("script \(hash)", response) }
        let info = try ok.body.json
        let what = "Nexus script \(hash)"
        let type = try LedgerValues.required(info._type, "\(what) type")
        let bytes = try LedgerValues.hexBytes(LedgerValues.required(info.cbor, "\(what) cbor"), "\(what) cbor")
        let script: ScriptType
        switch type.lowercased() {
        case "timelock", "native": script = .nativeScript(try NativeScript.fromCBOR(data: bytes))
        case "plutusv1": script = .plutusV1Script(PlutusV1Script(data: bytes))
        case "plutusv2": script = .plutusV2Script(PlutusV2Script(data: bytes))
        case "plutusv3": script = .plutusV3Script(PlutusV3Script(data: bytes))
        default: throw CardanoChainError.valueError("\(what) has unknown type \(type)")
        }
        let actual = try SwiftCardanoCore.scriptHash(script: script).payload.toHex
        guard actual == hash.lowercased() else {
            throw CardanoChainError.valueError("Nexus script hashes to \(actual), not the requested \(hash)")
        }
        return script
    }

    // MARK: - Transactions

    public func transactionCBOR(hash: TransactionId) async throws -> Data {
        let response = try await api.client.transactionsCbor(
            path: .init(txHash: hash.payload.toHex), query: .init(network: net()))
        guard case .ok(let ok) = response, let cbor = try ok.body.json.cbor else {
            throw fail("transaction \(hash) CBOR", response)
        }
        return try LedgerValues.hexBytes(cbor, "Nexus transaction \(hash) CBOR")
    }

    public func submitTxCBOR(cbor: Data) async throws -> String {
        let response = try await api.client.submitTransaction(
            query: .init(network: net()), body: .applicationCbor(HTTPBody(cbor)))
        guard case .ok(let ok) = response else {
            throw CardanoChainError.transactionFailed("Nexus submit failed: \(response)")
        }
        let echoed: String
        switch ok.body {
        case .json(let text): echoed = text
        case .any(let body): echoed = try await String(collecting: body, upTo: 1024)
        }
        let trimmed = echoed.trimmingCharacters(in: CharacterSet(charactersIn: "\"").union(.whitespacesAndNewlines))
        return try LedgerValues.submittedTransactionId(echoed: trimmed, cbor: cbor, "Nexus submit")
    }

    public func evaluateTxCBOR(cbor: Data) async throws -> [String: ExecutionUnits] {
        let response = try await api.client.evaluateTransaction(
            query: .init(network: net()), body: .json(.init(cbor: cbor.toHex)))
        guard case .ok(let ok) = response else {
            throw CardanoChainError.transactionFailed("Nexus evaluation failed: \(response)")
        }
        var units: [String: ExecutionUnits] = [:]
        for entry in try ok.body.json {
            let what = "Nexus evaluation"
            let key = try LedgerValues.redeemerKey(
                purpose: LedgerValues.required(entry.redeemerTag, "\(what) redeemerTag"),
                index: LedgerValues.required(entry.index, "\(what) index"), what)
            units[key] = ExecutionUnits(
                mem: try LedgerValues.required(entry.exUnits?.mem, "\(what) mem").checked("\(what) mem"),
                steps: try LedgerValues.required(entry.exUnits?.steps, "\(what) steps").checked("\(what) steps")
            )
        }
        return units
    }

    // MARK: - Stake

    public func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        let bech32 = try address.toBech32()
        let response = try await api.client.getAccountInformation(
            path: .init(stakeAddress: bech32), query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("account \(bech32)", response) }
        let account = try ok.body.json
        return [
            StakeAddressInfo(
                active: try LedgerValues.required(account.active, "Nexus account active"),
                activeEpoch: try account.activeEpoch.map { try $0.checked("Nexus activeEpoch") },
                address: account.stakeAddress ?? bech32,
                rewardAccountBalance: try LedgerValues.integer(
                    text: account.withdrawableAmount ?? "0", "Nexus withdrawableAmount"),
                stakeDelegation: try account.poolId.map { try PoolOperator(from: $0) },
                voteDelegation: try account.drepId.map { try DRep(from: $0) }
            )
        ]
    }

    public func stakePools() async throws -> [PoolOperator] {
        let rows = try await allPages("stake pools") { page, pageSize in
            let response = try await api.client.getPools(query: .init(network: net(), page: page, pageSize: pageSize))
            guard case .ok(let ok) = response else { throw fail("stake pools", response) }
            return try ok.body.json
        }
        return try rows
            .filter { ($0.poolStatus ?? "").lowercased() != "retired" }
            .map { try PoolOperator(from: LedgerValues.required($0.poolIdBech32, "Nexus poolIdBech32")) }
    }

    public func stakePoolInfo(poolId: String) async throws -> StakePoolInfo {
        try await stakePoolInfo(poolId: poolId, strict: false)
    }

    public func stakePoolInfo(poolId: String, strict: Bool) async throws -> StakePoolInfo {
        let response = try await api.client.getPoolInformation(path: .init(id: poolId), query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("pool \(poolId)", response) }
        let pool = try ok.body.json
        let what = "Nexus pool \(poolId)"

        var metadata: PoolMetadata?
        if pool.metaUrl != nil || pool.metaHash != nil {
            let url = try LedgerValues.url(LedgerValues.required(pool.metaUrl, "\(what) metaUrl"), "\(what) metaUrl")
            let hash = PoolMetadataHash(payload: try LedgerValues.hash32(
                hex: Self.hex(LedgerValues.required(pool.metaHash, "\(what) metaHash")), "\(what) metaHash"))
            do {
                metadata = try await PoolMetadata.fetch(url: url, poolMetadataHash: hash)
            } catch where !strict {
                metadata = try PoolMetadata(url: url, poolMetadataHash: hash)
            }
        }

        let relays = try (pool.relays ?? []).map { relay in
            try LedgerValues.relay(
                port: relay.port.map(Int.init), ipv4: relay.ipv4, ipv6: relay.ipv6,
                dnsName: relay.dns, srvName: nil, "\(what) relay")
        }

        let rewardAccount = try Address(from: .string(LedgerValues.required(pool.rewardAddr, "\(what) rewardAddr")))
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
                hex: LedgerValues.required(pool.vrfKeyHash, "\(what) vrfKeyHash"), as: VrfKeyHash.self, "\(what) vrfKeyHash"),
            pledge: try LedgerValues.integer(LedgerValues.required(pool.pledgeDeclared, "\(what) pledgeDeclared"), "\(what) pledgeDeclared"),
            cost: try LedgerValues.integer(LedgerValues.required(pool.fixedCost, "\(what) fixedCost"), "\(what) fixedCost"),
            margin: try LedgerValues.unitInterval(double: pool.marginPct, "\(what) marginPct"),
            rewardAccount: RewardAccountHash(payload: rewardAccount.toBytes()),
            poolOwners: .list(owners),
            relays: relays,
            poolMetadata: metadata
        )

        // `poolStatus` is the last certificate (REGISTRATION, UPDATE,
        // RETIREMENT) on this route and a state on the list; a retirement
        // epoch says which side of it the pool is.
        let status: PoolStatus?
        if let retiring = pool.retiringEpoch {
            status = try retiring > Int64(await epoch())
                ? .retiring(epoch: retiring.checked("\(what) retiringEpoch"))
                : .retired
        } else {
            switch (pool.poolStatus ?? "").lowercased() {
            case "registration", "registered", "update", "active": status = .registered
            case "retired", "retirement": status = .retired
            default: status = nil
            }
        }
        return StakePoolInfo(
            poolParams: params,
            liveStake: try pool.liveStake.map { try LedgerValues.integer($0, "\(what) liveStake") },
            activeStake: try pool.activeStake.map { try LedgerValues.integer($0, "\(what) activeStake") },
            status: status
        )
    }

    // MARK: - Governance

    public func drepInfo(drep: DRep) async throws -> DRepInfo {
        let drepId = try drep.id((.bech32, .cip129))
        let response = try await api.client.getGovernanceDRep(path: .init(drepId: drepId), query: .init(network: net()))
        // Nexus answers an unknown DRep with an undocumented, empty 404.
        if case .undocumented(statusCode: 404, _) = response {
            return DRepInfo(active: false, drep: drep, stake: 0, status: .notRegistered)
        }
        guard case .ok(let ok) = response else { throw fail("DRep \(drepId)", response) }
        let info = try ok.body.json
        let what = "Nexus DRep \(drepId)"
        let status = (info.status ?? "").uppercased()
        return DRepInfo(
            active: info.active ?? (status == "ACTIVE"),
            drep: drep,
            anchor: try LedgerValues.optionalAnchor(
                url: info.metaUrl, hash: info.metaHash.map(Self.hex), "\(what) anchor"),
            deposit: try info.deposit.map { try LedgerValues.integer($0, "\(what) deposit") },
            stake: try LedgerValues.integer(info.votingPower ?? 0, "\(what) votingPower"),
            expiry: try info.expiresEpochNo.map { try $0.checked("\(what) expiresEpochNo") },
            status: status == "RETIRED" ? .retired : .registered
        )
    }

    public func openGovActions() async throws -> [OpenGovAction] {
        let epoch = try LedgerValues.integer(try await self.epoch(), as: UInt64.self, "current epoch")
        let rows = try await allPages("governance proposals") { page, pageSize in
            let response = try await api.client.getProposals(
                query: .init(network: net(), page: page, pageSize: pageSize))
            guard case .ok(let ok) = response else { throw fail("governance proposals", response) }
            return try ok.body.json.items ?? []
        }
        return try rows.compactMap { p in
            let what = "Nexus proposal \(p.govActionId ?? p.txHash ?? "?")"
            let expiresAfter: UInt64? = try p.expiresEpoch.map { try $0.checked("\(what) expiresEpoch") }
            guard (p.status ?? "").uppercased() == "LIVE",
                  OpenGovAction.isOpen(expiresAfter: expiresAfter, in: epoch)
            else { return nil }
            return OpenGovAction(
                govActionId: GovActionID(
                    transactionID: try LedgerValues.hash(
                        hex: LedgerValues.required(p.txHash, "\(what) txHash"), as: TransactionId.self, "\(what) txHash"),
                    govActionIndex: try LedgerValues.required(p.index, "\(what) index").checked("\(what) index")
                ),
                type: try Self.govActionCode(LedgerValues.required(p._type, "\(what) type")),
                deposit: try p.deposit.map { try LedgerValues.integer($0, "\(what) deposit") },
                anchor: try LedgerValues.optionalAnchor(url: p.anchorUrl, hash: p.anchorHash, "\(what) anchor"),
                expiresAfter: expiresAfter
            )
        }
    }

    static func govActionCode(_ type: String) throws -> GovActionCode {
        switch type.uppercased() {
        case "PARAMETER_CHANGE_ACTION": .parameterChangeAction
        case "HARD_FORK_INITIATION_ACTION": .hardForkInitiationAction
        case "TREASURY_WITHDRAWALS_ACTION": .treasuryWithdrawalsAction
        case "NO_CONFIDENCE": .noConfidence
        case "UPDATE_COMMITTEE": .updateCommittee
        case "NEW_CONSTITUTION": .newConstitution
        case "INFO_ACTION": .infoAction
        default: throw CardanoChainError.valueError("Unknown governance action type \(type)")
        }
    }
}
