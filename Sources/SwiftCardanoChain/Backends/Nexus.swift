import BigInt
import Foundation
import OpenAPIRuntime
import OpenAPIURLSession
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
/// Nexus has no treasury route and no KES period state, so ``treasury()`` and
/// ``kesPeriodInfo(pool:opCert:)`` throw ``CardanoChainError/notImplemented(_:)``.
public actor NexusChainContext: ChainContext {
    nonisolated public var name: String { "Nexus" }
    nonisolated public var type: ContextType { .online }
    nonisolated public var networkId: NetworkId { network.networkId }

    /// The generated Nexus client.
    ///
    /// The client that a context makes limits how deep the JSON of a reply nests, to 64
    /// arrays and objects. A request for the JSON of a script, a datum or metadata throws
    /// when the reply is deeper; in any other reply, such as a list, what is deeper reads as
    /// `null`. A client you pass in has no such limit.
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
        self.api = try Nexus(
            network: nexusNetwork, apiKey: key, environmentVariable: nil,
            // The client Nexus would make, with a limit on how deep its replies nest.
            client: client ?? SwiftNexusAPI.Client(
                serverURL: try nexusNetwork.url(),
                transport: URLSessionTransport(),
                middlewares: [
                    JSONDepthMiddleware(), HeaderMiddleware(name: .init("X-Api-Key")!, value: key),
                    SubmitResponseMiddleware(),
                ]
            )
        )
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
    ///
    /// - Parameter fetch: Reads one page, and the number of rows Nexus says the whole list
    ///   has, for the lists it gives one for. Fewer rows than that throw.
    private func allPages<T>(
        _ what: String,
        _ fetch: (_ page: Int32, _ pageSize: Int32) async throws -> (rows: [T], total: Int64?)
    ) async throws -> [T] {
        var rows: [T] = []
        for page in 1...max(maxPages, 1) {
            let (batch, total) = try await fetch(Int32(page), Int32(Self.pageSize))
            rows.append(contentsOf: batch)
            if batch.count < Self.pageSize {
                if let total, Int64(rows.count) < total {
                    throw CardanoChainError.operationError(
                        "Nexus \(what): the list ended after \(rows.count) of \(total) rows")
                }
                return rows
            }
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
        let value = try await protocolParameters(epoch: current)
        _protocolParameters = (current, value)
        return value
    }

    /// The current protocol parameters, without the cache.
    public func queryProtocolParameters() async throws -> ProtocolParameters {
        try await protocolParameters(epoch: try await epoch())
    }

    /// The protocol parameters of one epoch. Nexus also has a route for the latest ones, but
    /// its reply does not say which epoch they are of, and it can be minutes behind.
    private func protocolParameters(epoch: Int) async throws -> ProtocolParameters {
        let response = try await api.client.getEpochParams(
            query: .init(network: net(), epochNo: try epoch.checked("Nexus epoch")))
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

    /// Every output at `address`.
    ///
    /// Nexus lists the outputs in pages of 100 and does not say how many there are. An
    /// output that arrives or is spent while a longer list is read moves the rows after it.
    /// A list that names an output twice is refused, but one that lost an output that way
    /// cannot be told from a complete one.
    public func utxos(address: Address) async throws -> [UTxO] {
        try await DeepStack.run { try await readUTxOs(address: address) }
    }

    private func readUTxOs(address: Address) async throws -> [UTxO] {
        let bech32 = try address.toBech32()
        let rows = try await allPages("UTxOs of \(bech32)") { page, pageSize in
            let response = try await api.client.getUtxosByAddress(
                path: .init(address: bech32), query: .init(network: net(), page: page, pageSize: pageSize))
            guard case .ok(let ok) = response else { throw fail("UTxOs of \(bech32)", response) }
            return (try ok.body.json, nil)
        }
        let utxos = try rows.map { row in
            let txHash = try LedgerValues.required(row.txHash, "Nexus UTxO txHash")
            let index = try LedgerValues.required(row.txIndex, "Nexus UTxO txIndex")
            let what = "Nexus UTxO \(txHash)#\(index)"
            // `cborHex` is the whole `[input, output]` pair as the ledger encodes it.
            let utxo = try UTxO.fromCBOR(data: LedgerValues.hexBytes(
                LedgerValues.required(row.cborHex, "\(what) cborHex"), "\(what) cborHex"))
            try LedgerValues.sameOutput(txHash: txHash, index: index, as: utxo.input, "\(what) cborHex")
            try LedgerValues.same(
                Self.address(of: utxo.output, askedFor: address), as: address, "\(what) address")
            guard row.spent != true else {
                throw CardanoChainError.valueError("\(what) is listed as unspent and marked spent")
            }
            return utxo
        }
        try LedgerValues.unrepeated(utxos.map(\.input), "Nexus UTxOs of \(bech32)")
        return utxos
    }

    /// The address of `output` to compare with the one asked for: its stake address when
    /// that is what was asked for, whose outputs have payment parts of their own.
    private static func address(of output: TransactionOutput, askedFor requested: Address) throws -> Address {
        guard requested.byronAddress == nil, requested.paymentPart == nil, output.address.stakingPart != nil else {
            return output.address
        }
        return try Address(paymentPart: nil, stakingPart: output.address.stakingPart, network: output.address.network)
    }

    /// The output `input` names, and whether a later transaction spent it.
    public func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        try await DeepStack.run { try await readUTxO(input: input) }
    }

    private func readUTxO(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        let txHash = input.transactionId.payload.toHex
        let index = try LedgerValues.integer(input.index, as: Int32.self, "output index")
        let response = try await api.client.getUtxos(
            query: .init(network: net()), body: .json([.init(txHash: txHash, outputIndex: index)]))
        if case .notFound = response { return nil }
        guard case .ok(let ok) = response else { throw fail("UTxO \(txHash)#\(index)", response) }
        let rows = try ok.body.json
        let what = "Nexus UTxO \(txHash)#\(index)"
        // No row at all is an output Nexus does not have. A row for another one is not an answer.
        guard let row = rows.first(where: { $0.txHash?.lowercased() == txHash && $0.outputIndex == index })
            ?? rows.first
        else { return nil }
        try LedgerValues.sameOutput(txHash: row.txHash, index: row.outputIndex, as: input, what)

        var coin: BigInt?
        var multiAsset = MultiAsset([:])
        for amount in try LedgerValues.required(row.amounts, "\(what) amounts") {
            let unit = try LedgerValues.required(amount.unit, "\(what) amount unit")
            let quantity = try LedgerValues.outputQuantity(
                text: LedgerValues.required(amount.quantity, "\(what) \(unit) quantity"), "\(what) \(unit) quantity")
            if unit == "lovelace" {
                coin = quantity
                continue
            }
            let (policyId, assetName) = try LedgerValues.asset(unit: unit, "\(what) asset unit")
            if multiAsset[policyId] == nil { multiAsset[policyId] = Asset([:]) }
            multiAsset[policyId]?[assetName] = quantity
        }
        let lovelace = try LedgerValues.required(coin, "\(what) lovelace")
        // Nexus also gives the ada amount on its own.
        if let amount = row.lovelaceAmount, BigInt(amount) != lovelace {
            throw CardanoChainError.valueError("\(what): lovelace_amount \(amount) is not the \(lovelace) in amounts")
        }

        var datumHash: DatumHash?
        var datumOption: DatumOption?
        if let inline = row.inlineDatum {
            var bytes = try LedgerValues.hexBytes(inline, "\(what) inline_datum")
            if let hash = row.dataHash { bytes = try LedgerValues.checkedDatum(bytes, hash: hash, "\(what) datum") }
            datumOption = DatumOption(datum: try PlutusData.fromCBOR(data: bytes))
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
                amount: Value(coin: lovelace, multiAsset: multiAsset),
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
        return try LedgerValues.checkedScript(script, hash: hash, "Nexus script")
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
        let what = "Nexus evaluation"
        return try LedgerValues.completeEvaluation(
            ok.body.json.map { entry in
                let key = try LedgerValues.redeemerKey(
                    purpose: LedgerValues.required(entry.redeemerTag, "\(what) redeemerTag"),
                    index: LedgerValues.required(entry.index, "\(what) index"), what)
                return (key, try LedgerValues.executionUnits(
                    mem: entry.exUnits?.mem, steps: entry.exUnits?.steps, "\(what) \(key)"))
            },
            of: cbor, what)
    }

    // MARK: - Stake

    public func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        let bech32 = try address.toBech32()
        let response = try await api.client.getAccountInformation(
            path: .init(stakeAddress: bech32), query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("account \(bech32)", response) }
        let account = try ok.body.json
        try LedgerValues.sameAddress(account.stakeAddress, as: address, "Nexus account stakeAddress")
        let info = StakeAddressInfo(
            // Nexus's `active` says whether the account delegates to a pool.
            active: account.registered ?? false,
            activeEpoch: try account.activeEpoch.map { try $0.checked("Nexus activeEpoch") },
            address: bech32,
            rewardAccountBalance: try LedgerValues.integer(
                text: LedgerValues.required(account.withdrawableAmount, "Nexus withdrawableAmount"),
                "Nexus withdrawableAmount"),
            stakeDelegation: try account.poolId.map { try PoolOperator(from: $0) },
            voteDelegation: try account.drepId.map { try DRep(from: $0) }
        )
        // Null when the provider behind Nexus cannot tell.
        return [account.registered == nil ? try Self.withoutActive(info) : info]
    }

    /// `info` with `active` unknown, which only the decoder of `StakeAddressInfo` can make it.
    private static func withoutActive(_ info: StakeAddressInfo) throws -> StakeAddressInfo {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(info)) as? [String: Any]
        let known = json?.filter { $0.key != "active" } ?? [:]
        let result = try JSONDecoder().decode(
            StakeAddressInfo.self, from: JSONSerialization.data(withJSONObject: known))
        // That decoder leaves out a delegation it cannot read.
        guard result.stakeDelegation == info.stakeDelegation, result.voteDelegation == info.voteDelegation else {
            throw CardanoChainError.valueError("Nexus account \(info.address): the delegation cannot be carried over")
        }
        return result
    }

    /// Nexus's pool list, in one request: without a page number it sends every pool, so none
    /// moves from one page to another in between.
    private func pools() async throws -> [Components.Schemas.PoolDto] {
        let response = try await api.client.getPools(query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("stake pools", response) }
        let rows = try ok.body.json
        try LedgerValues.unrepeated(rows.compactMap(\.poolIdBech32), "Nexus stake pools")
        return rows
    }

    public func stakePools() async throws -> [PoolOperator] {
        try await pools()
            .filter { try LedgerValues.required($0.poolStatus, "Nexus poolStatus").lowercased() != "retired" }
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
        try LedgerValues.samePool(pool.poolIdBech32 ?? pool.poolIdHex, as: poolId, "\(what) id")

        var metadata: PoolMetadata?
        if pool.metaUrl != nil || pool.metaHash != nil {
            let url = try LedgerValues.url(LedgerValues.required(pool.metaUrl, "\(what) metaUrl"), "\(what) metaUrl")
            let hash = try LedgerValues.poolMetadataHash(
                hex: Self.hex(LedgerValues.required(pool.metaHash, "\(what) metaHash")), "\(what) metaHash")
            metadata = try await PoolMetadataDownload.metadata(url: url, hash: hash, strict: strict)
        }

        let relays = try LedgerValues.required(pool.relays, "\(what) relays").map { relay in
            try LedgerValues.relay(
                port: relay.port.map(Int.init), ipv4: relay.ipv4, ipv6: relay.ipv6,
                dnsName: relay.dns, srvName: nil, "\(what) relay")
        }

        let rewardAccount = try Address(from: .string(LedgerValues.required(pool.rewardAddr, "\(what) rewardAddr")))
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
            switch pool.poolStatus?.lowercased() {
            case "registration", "registered", "update", "active": status = .registered
            case "retired", "retirement": status = .retired
            case nil: status = nil
            case let other?: throw CardanoChainError.valueError("\(what) has unknown status \(other)")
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
        try LedgerValues.same(
            info.drepId.map { try DRep(from: $0).credential }, as: drep.credential, "\(what) drepId")
        let state = try LedgerValues.required(info.status, "\(what) status").uppercased()
        let status: DRepStatus
        switch state {
        // An inactive DRep is registered but has not voted for a while.
        case "ACTIVE", "INACTIVE": status = .registered
        case "RETIRED": status = .retired
        default: throw CardanoChainError.valueError("\(what) has unknown status \(state)")
        }
        return DRepInfo(
            active: info.active ?? (state == "ACTIVE"),
            drep: drep,
            anchor: try LedgerValues.optionalAnchor(
                url: info.metaUrl, hash: info.metaHash.map(Self.hex), "\(what) anchor"),
            deposit: try info.deposit.map { try LedgerValues.integer($0, "\(what) deposit") },
            stake: try LedgerValues.integer(
                LedgerValues.required(info.votingPower, "\(what) votingPower"), "\(what) votingPower"),
            expiry: try info.expiresEpochNo.map { try $0.checked("\(what) expiresEpochNo") },
            status: status
        )
    }

    /// Every row of Nexus's proposal list.
    private func proposals() async throws -> [Components.Schemas.GovProposalDto] {
        let what = "governance proposals"
        let rows = try await allPages(what) { page, pageSize in
            let response = try await api.client.getProposals(
                query: .init(network: net(), page: page, pageSize: pageSize))
            guard case .ok(let ok) = response else { throw fail(what, response) }
            let body = try ok.body.json
            return (try LedgerValues.required(body.items, "Nexus \(what) items"), body.total)
        }
        try LedgerValues.unrepeated(
            rows.map { "\($0.txHash?.lowercased() ?? "?")#\($0.index ?? -1)" }, "Nexus \(what)")
        return rows
    }

    public func openGovActions() async throws -> [OpenGovAction] {
        let epoch = try LedgerValues.integer(try await self.epoch(), as: UInt64.self, "current epoch")
        let rows = try await proposals()
        return try rows.compactMap { p in
            let what = "Nexus proposal \(p.govActionId ?? p.txHash ?? "?")"
            let expiresAfter: UInt64? = try p.expiresEpoch.map { try $0.checked("\(what) expiresEpoch") }
            guard try Self.reportedStatus(p.status, what) == nil,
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

    /// A governance action id as Nexus's path takes it: `{txHash}#{index}`.
    private static func pathID(_ id: GovActionID) -> String {
        "\(id.transactionID.payload.toHex)#\(id.govActionIndex)"
    }

    /// The status Nexus reports, which comes without the epoch it was reached.
    /// `nil` is an open action, so a reply without a status throws.
    static func reportedStatus(_ status: String?, _ what: @autoclosure () -> String) throws -> GovActionStatus? {
        let what = what()
        let status = try LedgerValues.required(status, "\(what) status")
        return switch status.uppercased() {
        case "LIVE", "ACTIVE": nil
        case "RATIFIED": .ratified
        case "ENACTED": .enacted
        case "DROPPED": .dropped
        case "EXPIRED": .expired
        default: throw CardanoChainError.valueError("\(what) has unknown status \(status)")
        }
    }

    /// The proposal procedure of an action, from the bytes of its transaction.
    private func proposalProcedure(_ id: GovActionID, cache: inout [TransactionId: Data]) async throws -> ProposalProcedure {
        let cbor: Data
        if let cached = cache[id.transactionID] {
            cbor = cached
        } else {
            cbor = try await transactionCBOR(hash: id.transactionID)
            cache[id.transactionID] = cbor
        }
        return try LedgerValues.proposal(id, inTransaction: cbor, "Nexus governance action \(Self.pathID(id))")
    }

    private func proposal(_ id: GovActionID) async throws -> Components.Schemas.GovProposalDetailDto {
        let response = try await api.client.getProposal(
            path: .init(govActionId: Self.pathID(id)), query: .init(network: net()))
        if case .undocumented(statusCode: 404, _) = response {
            throw CardanoChainError.valueError("Governance action \(Self.pathID(id)) not found")
        }
        guard case .ok(let ok) = response else { throw fail("governance action \(Self.pathID(id))", response) }
        let detail = try ok.body.json
        let what = "Nexus governance action \(Self.pathID(id))"
        try LedgerValues.same(
            detail.txHash.map { try LedgerValues.hash(hex: $0, as: TransactionId.self, "\(what) txHash") },
            as: id.transactionID, "\(what) txHash")
        try LedgerValues.same(detail.index.map(Int64.init), as: Int64(id.govActionIndex), "\(what) index")
        return detail
    }

    /// The votes on an action, one per voter. Nexus lists each voter's
    /// latest vote, newest first; they are put in the order they were cast.
    private func votes(_ id: GovActionID) async throws
        -> (committee: [CommitteeVote], dRep: [DRepVote], stakePool: [StakePoolVote])
    {
        let what = "Nexus votes on \(Self.pathID(id))"
        let rows = try await allPages("votes on \(Self.pathID(id))") { page, pageSize in
            let response = try await api.client.getProposalVotes(
                path: .init(govActionId: Self.pathID(id)),
                query: .init(network: net(), page: page, pageSize: pageSize))
            guard case .ok(let ok) = response else { throw fail("votes on \(Self.pathID(id))", response) }
            let body = try ok.body.json
            return (try LedgerValues.required(body.items, "\(what) items"), body.total)
        }

        var committee: [CommitteeVote] = []
        var dRep: [DRepVote] = []
        var stakePool: [StakePoolVote] = []
        var committeeIndex: [CommitteeHotCredential: Int] = [:]
        var dRepIndex: [DRepCredential: Int] = [:]
        var stakePoolIndex: [PoolOperator: Int] = [:]

        /// Each voter keeps the place of their first vote and the value of their last.
        func cast<Voter: Hashable, Cast>(_ voter: Voter, _ cast: Cast, into votes: inout [Cast], index: inout [Voter: Int]) {
            if let position = index[voter] {
                votes[position] = cast
            } else {
                index[voter] = votes.count
                votes.append(cast)
            }
        }

        let ordered = rows.enumerated()
            .sorted { ($0.element.votedAt ?? 0, -$0.offset) < ($1.element.votedAt ?? 0, -$1.offset) }
            .map(\.element)
        for row in ordered {
            let vote: Vote
            switch (row.vote ?? "").lowercased() {
            case "yes": vote = .yes
            case "no": vote = .no
            case "abstain": vote = .abstain
            default: throw CardanoChainError.valueError("\(what): unknown vote \(row.vote ?? "nil")")
            }
            let hash = try LedgerValues.required(row.voterHash, "\(what) voterHash")
            // A stake pool's vote needs no such flag: its voter is always a key.
            func credential() throws -> CredentialType {
                try LedgerValues.credential(
                    isScript: LedgerValues.required(row.hasScript, "\(what) hasScript"), hex: hash, "\(what) voterHash")
            }

            switch (row.voterRole ?? "").lowercased() {
            case "constitutionalcommittee":
                let credential = CommitteeHotCredential(credential: try credential())
                cast(credential, .init(credential: credential, vote: vote), into: &committee, index: &committeeIndex)
            case "drep":
                let credential = DRepCredential(credential: try credential())
                cast(credential, .init(credential: credential, vote: vote), into: &dRep, index: &dRepIndex)
            case "spo":
                let pool = try PoolOperator(from: LedgerValues.required(row.voterId, "\(what) voterId"))
                cast(pool, .init(poolOperator: pool, vote: vote), into: &stakePool, index: &stakePoolIndex)
            default:
                throw CardanoChainError.valueError("\(what): unknown voter role \(row.voterRole ?? "nil")")
            }
        }
        return (committee, dRep, stakePool)
    }

    private func votes(
        _ id: GovActionID, status: String?, submittedEpoch: Int32?, expiresEpoch: Int32?,
        cache: inout [TransactionId: Data]
    ) async throws -> GovActionVotes {
        let what = "Nexus governance action \(Self.pathID(id))"
        let procedure = try await proposalProcedure(id, cache: &cache)
        let votes = try await votes(id)
        return GovActionVotes(
            govActionId: id,
            govAction: procedure.govAction,
            committeeVotes: votes.committee,
            dRepVotes: votes.dRep,
            stakePoolVotes: votes.stakePool,
            deposit: procedure.deposit,
            depositReturnAddr: procedure.rewardAccount,
            anchor: procedure.anchor,
            proposedIn: try submittedEpoch.map { try $0.checked("\(what) submittedEpoch") },
            expiresAfter: try expiresEpoch.map { try $0.checked("\(what) expiresEpoch") },
            reportedStatus: try Self.reportedStatus(status, what)
        )
    }

    /// The action, from its transaction, with Nexus's status and epochs.
    /// Nexus gives no ratified, enacted, dropped or expired epoch, only the
    /// status reached, so ``GovActionInfo/reportedStatus`` carries it.
    public func govActionInfo(govActionID: GovActionID) async throws -> GovActionInfo {
        let what = "Nexus governance action \(Self.pathID(govActionID))"
        let detail = try await proposal(govActionID)
        var cache: [TransactionId: Data] = [:]
        let procedure = try await proposalProcedure(govActionID, cache: &cache)
        return GovActionInfo(
            govActionId: govActionID,
            govAction: procedure.govAction,
            proposedIn: try detail.submittedEpoch.map { try $0.checked("\(what) submittedEpoch") },
            expiresAfter: try detail.expiresEpoch.map { try $0.checked("\(what) expiresEpoch") },
            reportedStatus: try Self.reportedStatus(detail.status, what)
        )
    }

    public func govActionVotes(govActionID: GovActionID) async throws -> GovActionVotes {
        let detail = try await proposal(govActionID)
        var cache: [TransactionId: Data] = [:]
        return try await votes(
            govActionID, status: detail.status, submittedEpoch: detail.submittedEpoch,
            expiresEpoch: detail.expiresEpoch, cache: &cache)
    }

    /// Every governance action ever proposed, oldest first, with its votes.
    /// That is the list, then each action's transaction and votes: two
    /// requests or more per action.
    ///
    /// - Throws: ``IncompleteListError`` with every other action when what Nexus gives for
    ///   one cannot be read, such as a proposal that does not decode.
    public func govActionsAll() async throws -> [GovActionVotes] {
        let rows = try await proposals()
        var cache: [TransactionId: Data] = [:]
        var results: [(slot: Int64, index: Int32, votes: GovActionVotes)] = []
        var unreadable: [UnreadableItem] = []
        for row in rows {
            let what = "Nexus proposal \(row.govActionId ?? row.txHash ?? "?")"
            let id = GovActionID(
                transactionID: try LedgerValues.hash(
                    hex: LedgerValues.required(row.txHash, "\(what) txHash"), as: TransactionId.self, "\(what) txHash"),
                govActionIndex: try LedgerValues.required(row.index, "\(what) index").checked("\(what) index"))
            do {
                let votes = try await votes(
                    id, status: row.status, submittedEpoch: row.submittedEpoch, expiresEpoch: row.expiresEpoch,
                    cache: &cache)
                results.append((row.slot ?? 0, row.index ?? 0, votes))
            } catch CardanoChainError.valueError(let reason) {
                // What was sent for this action cannot be read. A request that failed is
                // another error, and ends the call.
                unreadable.append(UnreadableItem(id: Self.pathID(id), reason: reason ?? "not readable"))
            }
        }
        let actions = results.sorted { ($0.slot, $0.index) < ($1.slot, $1.index) }.map(\.votes)
        guard unreadable.isEmpty else {
            throw IncompleteListError(list: "Nexus governance actions", readable: actions, unreadable: unreadable)
        }
        return actions
    }

    // MARK: - Constitutional committee

    private func committee() async throws -> (reply: Components.Schemas.CommitteeDto, members: [Components.Schemas.CommitteeMemberDto]) {
        let response = try await api.client.getCommittee(query: .init(network: net()))
        guard case .ok(let ok) = response else { throw fail("committee", response) }
        let reply = try ok.body.json
        return (reply, try LedgerValues.required(reply.members, "Nexus committee members"))
    }

    private static func coldCredential(
        _ member: Components.Schemas.CommitteeMemberDto, _ what: String
    ) throws -> CommitteeColdCredential {
        let hash = try LedgerValues.required(member.hash, "\(what) hash")
        switch (member.credType ?? "").uppercased() {
        case "SCRIPTHASH":
            return CommitteeColdCredential(credential: .scriptHash(
                try LedgerValues.hash(hex: hash, as: ScriptHash.self, "\(what) hash")))
        case "ADDR_KEYHASH", "KEYHASH":
            return CommitteeColdCredential(credential: .verificationKeyHash(
                try LedgerValues.hash(hex: hash, as: VerificationKeyHash.self, "\(what) hash")))
        default:
            throw CardanoChainError.valueError("\(what): unknown credential type \(member.credType ?? "nil")")
        }
    }

    /// A member is active until the end of its term's last epoch.
    private static func memberStatus(expiration: EpochNumber?, epoch: Int) -> CommitteeMemberStatus {
        guard let expiration else { return .active }
        return expiration >= UInt64(max(epoch, 0)) ? .active : .expired
    }

    /// The current committee and its quorum.
    ///
    /// Nexus lists each member's hot key hashes without saying whether they
    /// are keys or scripts, so ``CommitteeStateInfo/Member/hotCredential`` is
    /// `nil`. A member's status comes from its term: Nexus does not report
    /// resignations.
    public func committeeState() async throws -> CommitteeStateInfo {
        let (committee, listed) = try await committee()
        let epoch = try await epoch()
        let members = try listed.map { member in
            let what = "Nexus committee member \(member.hash ?? "?")"
            let expiration: EpochNumber? = try member.expiredEpoch.map { try $0.checked("\(what) expiredEpoch") }
            return CommitteeStateInfo.Member(
                coldCredential: try Self.coldCredential(member, what),
                hotCredential: nil,
                expiration: expiration,
                status: Self.memberStatus(expiration: expiration, epoch: epoch))
        }
        let threshold: UnitInterval?
        switch (committee.thresholdNumerator, committee.thresholdDenominator) {
        case let (numerator?, denominator?):
            threshold = try LedgerValues.unitInterval(text: "\(numerator)/\(denominator)", "Nexus committee threshold")
        case (nil, nil):
            threshold = nil
        default:
            throw CardanoChainError.valueError("Nexus committee threshold has only half a fraction")
        }
        return CommitteeStateInfo(members: members, threshold: threshold)
    }

    public func committeeMemberInfo(cold: CommitteeColdCredential) async throws -> CommitteeMemberInfo {
        let committee = try await committee()
        let epoch = try await epoch()
        for member in committee.members {
            let what = "Nexus committee member \(member.hash ?? "?")"
            guard try Self.coldCredential(member, what) == cold else { continue }
            let expiration: EpochNumber? = try member.expiredEpoch.map { try $0.checked("\(what) expiredEpoch") }
            return CommitteeMemberInfo(
                coldCredential: cold, hotCredential: nil, expiration: expiration,
                status: Self.memberStatus(expiration: expiration, epoch: epoch))
        }
        throw CardanoChainError.valueError("Committee member not found for cold credential: \(cold)")
    }

    /// The member whose current hot key is `hot`: the last of the hashes
    /// Nexus lists for it. A hot key the member has since replaced is not found.
    public func committeeMemberInfo(hot: CommitteeHotCredential) async throws -> CommitteeMemberInfo {
        let committee = try await committee()
        let epoch = try await epoch()
        let hex = hot.credential.payload.toHex.lowercased()
        for member in committee.members where member.hotHashes?.last?.lowercased() == hex {
            let what = "Nexus committee member \(member.hash ?? "?")"
            let expiration: EpochNumber? = try member.expiredEpoch.map { try $0.checked("\(what) expiredEpoch") }
            return CommitteeMemberInfo(
                coldCredential: try Self.coldCredential(member, what), hotCredential: hot, expiration: expiration,
                status: Self.memberStatus(expiration: expiration, epoch: epoch))
        }
        throw CardanoChainError.valueError("Committee member not found for hot credential: \(hot)")
    }

    // MARK: - Stake distributions

    /// Every registered DRep's voting power, from Nexus's DRep list.
    ///
    /// Retired DReps are left out. So are the always-abstain and
    /// always-no-confidence options: Nexus's DRep list does not have them, and
    /// the only route that reports their power (an action's voting summary)
    /// fails with 504 on preprod.
    public func drepStakeDistribution() async throws -> [SwiftCardanoNetwork.DRepStakeEntry] {
        let rows = try await allPages("DReps") { page, pageSize in
            let response = try await api.client.searchGovernanceDReps(
                query: .init(network: net(), page: page, pageSize: pageSize))
            guard case .ok(let ok) = response else { throw fail("DReps", response) }
            let body = try ok.body.json
            return (try LedgerValues.required(body.items, "Nexus DReps items"), body.total)
        }
        try LedgerValues.unrepeated(rows.compactMap(\.drepId), "Nexus DReps")
        return try rows.compactMap { row -> SwiftCardanoNetwork.DRepStakeEntry? in
            let what = "Nexus DRep \(row.drepId ?? "?")"
            guard try LedgerValues.required(row.status, "\(what) status").uppercased() != "RETIRED" else { return nil }
            return .init(
                drep: try DRep(from: LedgerValues.required(row.drepId, "\(what) drepId")),
                stake: try LedgerValues.integer(LedgerValues.required(row.votingPower, "\(what) votingPower"), "\(what) votingPower"))
        }
    }

    /// Every pool's active stake, from Nexus's pool list; pools with none are left out.
    public func spoStakeDistribution() async throws -> [SwiftCardanoNetwork.SPOStakeEntry] {
        return try await pools().compactMap { row in
            let what = "Nexus pool \(row.poolIdBech32 ?? "?")"
            guard let stake = row.activeStake, stake > 0 else { return nil }
            return .init(
                poolOperator: try PoolOperator(from: LedgerValues.required(row.poolIdBech32, "\(what) poolIdBech32")),
                stake: try LedgerValues.integer(stake, "\(what) activeStake"))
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
