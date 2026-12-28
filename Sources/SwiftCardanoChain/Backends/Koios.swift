import BigInt
import Foundation
import OpenAPIRuntime
import OpenAPIURLSession
import SwiftCardanoCore
import SwiftCardanoNetwork
import SwiftKoios

/// A chain context implementation backed by the [Koios](https://www.koios.rest) distributed API.
///
/// `KoiosChainContext` queries the Koios elastic query layer, a community-run, elastic API
/// for Cardano. Unlike BlockFrost, Koios is decentralised — multiple community nodes serve the
/// same REST interface, so there is no single point of failure.
///
/// An API key is optional for low-volume usage; create one at https://www.koios.rest for
/// higher rate limits.
///
/// ## Creating a Context
///
/// ```swift
/// // Without an API key (rate-limited)
/// let context = try await KoiosChainContext(network: .mainnet)
///
/// // From an environment variable
/// let context = try await KoiosChainContext(
///     network: .mainnet,
///     environmentVariable: "KOIOS_API_KEY"
/// )
///
/// // With an API key directly
/// let context = try await KoiosChainContext(
///     apiKey: "your-koios-api-key",
///     network: .preprod
/// )
/// ```
///
/// ## Supported Networks
///
/// `.mainnet`, `.preprod`, `.preview`, `.guildnet`, `.sanchonet`
///
/// ## Topics
///
/// ### Creating a Context
/// - ``init(apiKey:network:basePath:environmentVariable:client:)``
///
/// ### Querying Chain State
/// - ``utxos(address:)``
/// - ``stakeAddressInfo(address:)``
/// - ``stakePools()``
/// - ``stakePoolInfo(poolId:)``
///
/// ### Transaction Operations
/// - ``submitTxCBOR(cbor:)``
/// - ``evaluateTxCBOR(cbor:)``
public actor KoiosChainContext: ChainContext {

    // MARK: - Properties

    nonisolated public var name: String { "Koios" }
    nonisolated public var type: ContextType { .online }

    /// The generated Koios client.
    ///
    /// The client that a context makes limits how deep the JSON of a reply nests, to 64
    /// arrays and objects. A request for the JSON of a script, a datum or metadata throws
    /// when the reply is deeper; in any other reply, such as a list, what is deeper reads as
    /// `null`. A client you pass in has no such limit.
    public let api: Koios
    private var epochInfo: Components.Schemas.EpochInfoPayload?
    private var _epochInfoFetch: Task<Components.Schemas.EpochInfoPayload, Error>?
    private var _genesisParameters: GenesisParameters?
    private var _genesisParametersFetch: Task<GenesisParameters, Error>?
    private var _protocolParameters: ProtocolParameters?
    private var _protocolParametersEpoch: Int?
    private var _protocolParametersFetch: Task<ProtocolParameters, Error>?
    private let _network: SwiftCardanoCore.Network
    private let referenceScripts = ReferenceScripts()

    /// Rows asked for per request, the most Koios serves.
    static let pageSize = 1000

    /// The most pages a list is read for. A longer list throws rather than coming back incomplete.
    private(set) var maxPages = 1000

    /// Sets ``maxPages``; for tests.
    func setMaxPages(_ pages: Int) { maxPages = pages }

    /// Every row of a Koios list, read `pageSize` at a time.
    ///
    /// - Parameters:
    ///   - what: What the list is, for errors.
    ///   - order: The columns that put the rows in one fixed order. Koios refuses a column
    ///     that the request selects others without.
    ///   - next: The parameters that ask for the rows after `last`, the `count`th.
    ///     Defaults to an offset.
    ///   - fetch: Sends the request.
    private func allRows<Row: Equatable>(
        _ what: String,
        order: String,
        next: (_ count: Int, _ last: Row) throws -> (name: String, value: String) = { count, _ in ("offset", "\(count)") },
        _ fetch: () async throws -> [Row]
    ) async throws -> [Row] {
        var rows: [Row] = []
        var pageStart: Row?
        for _ in 0..<max(maxPages, 1) {
            var parameters = [(name: "order", value: order), (name: "limit", value: "\(Self.pageSize)")]
            if let last = rows.last { parameters.append(try next(rows.count, last)) }
            let page = try await KoiosPagingMiddleware.$parameters.withValue(parameters) { try await fetch() }
            if let first = page.first, first == pageStart {
                throw CardanoChainError.koiosError(
                    "\(what): the server sent the same page twice, so the list would be incomplete. "
                        + "A client passed to KoiosChainContext needs KoiosPagingMiddleware.")
            }
            rows.append(contentsOf: page)
            // A server that sends more than a page has no limit to page around.
            if page.count != Self.pageSize { return rows }
            pageStart = page.first
        }
        throw CardanoChainError.koiosError(
            "\(what): more than \(maxPages) pages of \(Self.pageSize); refusing to return a partial list")
    }

    nonisolated public var networkId: NetworkId {
        _network.networkId
    }

    /// The era of the current protocol version.
    ///
    /// Taken from the protocol major version, not the epoch number: epoch
    /// numbers mark era boundaries only on mainnet.
    public func era() async throws -> Era? {
        LedgerValues.era(protocolMajor: try await protocolParameters().protocolVersion.major)
    }

    public func epoch() async throws -> Int {
        let info = try await currentEpochInfo()
        return try LedgerValues.required(info.epochNo, "Koios epoch_no").checked("Koios epoch_no")
    }

    /// Master cache for the latest Koios epoch metadata.
    ///
    /// `endTime` is the wall-clock instant the current epoch ends. While that's in the
    /// future the cache is fresh; otherwise we refresh, deduplicating concurrent callers
    /// through `_epochInfoFetch` so the network round-trip happens at most once at a time.
    /// Cache writes happen inside the Task body so the result lands in the cache even if
    /// the launching caller is cancelled mid-flight.
    private func currentEpochInfo() async throws -> Components.Schemas.EpochInfoPayload {
        if let cached = epochInfo,
           let endTime = cached.endTime,
           Date().timeIntervalSince1970 < endTime {
            return cached
        }
        if let inFlight = _epochInfoFetch { return try await inFlight.value }

        let task = Task<Components.Schemas.EpochInfoPayload, Error> {
            do {
                let value = try await self.fetchEpochInfoFromAPI()
                self.epochInfo = value
                self._epochInfoFetch = nil
                return value
            } catch {
                self._epochInfoFetch = nil
                throw error
            }
        }
        _epochInfoFetch = task
        return try await task.value
    }

    private func fetchEpochInfoFromAPI() async throws -> Components.Schemas.EpochInfoPayload {
        do {
            // Unfiltered, `epoch_info` returns every epoch in no set order, so
            // its first row is not the current one: ask for the tip's epoch.
            let tipEpoch = try await api.client.tip().ok.body.json.first?.epochNo
            guard let epochNo = tipEpoch else {
                throw CardanoChainError.koiosError("The tip has no epoch")
            }
            let response = try await api.client.epochInfo(.init(query: .init(_epochNo: String(epochNo))))
            guard let info = try response.ok.body.json.first else {
                throw CardanoChainError.koiosError("Empty epoch info response")
            }
            return info
        } catch let error as CardanoChainError {
            throw error
        } catch {
            throw CardanoChainError.koiosError("Failed to get epoch info: \(error)")
        }
    }

    public func lastBlockSlot() async throws -> Int {
        do {
            let response = try await api.client.tip()
            return try LedgerValues.required(response.ok.body.json.first?.absSlot, "Koios tip abs_slot")
                .checked("Koios tip abs_slot")
        } catch {
            throw CardanoChainError.koiosError("Failed to get tip: \(error)")
        }
    }

    public func genesisParameters() async throws -> GenesisParameters {
        if let cached = _genesisParameters { return cached }
        if let inFlight = _genesisParametersFetch { return try await inFlight.value }

        let task = Task<GenesisParameters, Error> {
            do {
                let value = try await self.fetchGenesisFromAPI()
                self._genesisParameters = value
                self._genesisParametersFetch = nil
                return value
            } catch {
                self._genesisParametersFetch = nil
                throw error
            }
        }
        _genesisParametersFetch = task
        return try await task.value
    }

    private func fetchGenesisFromAPI() async throws -> GenesisParameters {
        let response = try await api.client.genesis()
        do {
            let payloads = try response.ok.body.json
            guard let genesis = payloads.first else {
                throw CardanoChainError.koiosError("Genesis response was empty")
            }

            // Koios sends the genesis fields as strings, so each is read exactly
            // from its text. Provide meaningful errors if any required field is missing.
            func require<T: FixedWidthInteger>(_ value: String?, name: String) throws -> T {
                try LedgerValues.integer(
                    text: LedgerValues.required(value, "Koios genesis \(name)"), as: T.self, "Koios genesis \(name)")
            }

            let activeSlotsCoefficient = try LedgerValues.unitInterval(
                text: LedgerValues.required(genesis.activeslotcoeff, "Koios genesis activeslotcoeff"),
                "Koios genesis activeslotcoeff")
            let slotLengthText = try LedgerValues.required(genesis.slotlength, "Koios genesis slotlength")
            guard let slotLength = Decimal(string: slotLengthText, locale: Locale(identifier: "en_US_POSIX")),
                  slotLength > 0 else {
                throw CardanoChainError.koiosError("Invalid slot length \(slotLengthText) for slotlength")
            }

            return GenesisParameters(
                activeSlotsCoefficient: activeSlotsCoefficient,
                epochLength: try require(genesis.epochlength, name: "epochlength"),
                maxKesEvolutions: try require(genesis.maxkesrevolutions, name: "maxkesrevolutions"),
                maxLovelaceSupply: try require(genesis.maxlovelacesupply, name: "maxlovelacesupply"),
                networkId: try LedgerValues.required(genesis.networkid, "Koios genesis networkid"),
                networkMagic: try require(genesis.networkmagic, name: "networkmagic"),
                securityParam: try require(genesis.securityparam, name: "securityparam"),
                slotLength: slotLength,
                slotsPerKesPeriod: try require(genesis.slotsperkesperiod, name: "slotsperkesperiod"),
                systemStart: Date(timeIntervalSince1970: TimeInterval(
                    try LedgerValues.required(genesis.systemstart, "Koios genesis systemstart"))),
                updateQuorum: try require(genesis.updatequorum, name: "updatequorum")
            )
        } catch {
            throw CardanoChainError.koiosError("Failed to decode Genesis parameters: \(error)")
        }
    }

    public func protocolParameters() async throws -> ProtocolParameters {
        let currentEpoch = try await epoch()
        if let cached = _protocolParameters,
           _protocolParametersEpoch == currentEpoch {
            return cached
        }
        if let inFlight = _protocolParametersFetch { return try await inFlight.value }

        let task = Task<ProtocolParameters, Error> {
            do {
                let value = try await self.queryCurrentProtocolParams()
                self._protocolParameters = value
                self._protocolParametersEpoch = currentEpoch
                self._protocolParametersFetch = nil
                return value
            } catch {
                self._protocolParametersFetch = nil
                throw error
            }
        }
        _protocolParametersFetch = task
        return try await task.value
    }

    // MARK: - Initializers
    public init(
        apiKey: String? = nil,
        network: SwiftCardanoCore.Network? = .mainnet,
        basePath: String? = nil,
        environmentVariable: String? = nil,
        client: Client? = nil,
    ) async throws {
        self._network = network ?? .mainnet

        let koiosNetwork: SwiftKoios.Network
        switch network {
        case .mainnet:
            koiosNetwork = .mainnet
        case .guildnet:
            koiosNetwork = .guild
        case .preview:
            koiosNetwork = .preview
        case .preprod:
            koiosNetwork = .preprod
        case .sanchonet:
            koiosNetwork = .sancho
        default:
            throw CardanoChainError.unsupportedNetwork(
                "Unsupported network: \(String(describing: network))"
            )
        }

        var api = try Koios(
            network: koiosNetwork,
            apiKey: apiKey,
            basePath: basePath,
            environmentVariable: environmentVariable,
            client: client
        )
        if client == nil {
            // The same client, with paging.
            let serverURL = try basePath.flatMap { URL(string: $0) } ?? koiosNetwork.url()
            api = try Koios(
                network: koiosNetwork,
                apiKey: api.apiKey,
                basePath: basePath,
                client: Client(
                    serverURL: serverURL,
                    transport: URLSessionTransport(),
                    middlewares: Self.middlewares(apiKey: api.apiKey)
                )
            )
        }
        self.api = api

        // Initialize epoch info
        self.epochInfo = try await fetchEpochInfoFromAPI()
    }

    /// The middlewares of the client a context makes.
    static func middlewares(apiKey: String?) -> [any ClientMiddleware] {
        [
            JSONDepthMiddleware(), RateLimitMiddleware(), KoiosPagingMiddleware(),
            HeaderMiddleware(name: .init("Authorization")!, value: apiKey.map { "Bearer \($0)" } ?? ""),
        ]
    }

    // MARK: - Public Methods

    /// Query the chain tip
    ///
    /// - Returns: The current chain tip as a `ChainTip`.
    /// - Throws: CardanoChainError if the query fails
    public func chainTip() async throws -> ChainTip {
        do {
            let response = try await api.client.tip()
            let json = try response.ok.body.json

            guard let tip = json.first else {
                throw CardanoChainError.koiosError("Tip response was empty")
            }

            return ChainTip(
                block: try Self.tipBlockNumber(tip),
                epoch: try tip.epochNo.map { try $0.checked("Koios tip epoch_no") },
                era: nil,
                hash: tip.hash,
                slot: try tip.absSlot.map { try $0.checked("Koios tip abs_slot") },
                slotInEpoch: try tip.epochSlot.map { try $0.checked("Koios tip epoch_slot") },
                slotsToEpochEnd: nil,
                syncProgress: nil
            )
        } catch {
            throw CardanoChainError.koiosError("Failed to get tip: \(error)")
        }
    }

    /// The block number from a Koios tip row.
    ///
    /// Koios marks `block_no` deprecated in favour of a block height, but its tip schema
    /// exposes no height field, so this is still the only block number that endpoint returns.
    /// It is read back through the row's own `Codable` conformance under the documented wire
    /// key rather than off the deprecated property, which keeps the call site warning-free
    /// without dropping the value. A row without the key yields `nil` rather than block zero.
    static func tipBlockNumber(_ tip: Components.Schemas.TipPayload) throws -> BlockNumber? {
        guard let data = try? JSONEncoder().encode(tip),
            let object = try? JSONDecoder().decode(ChainJSON.self, from: data)
        else { return nil }
        return try LedgerValues.integer(json: object["block_no"], "Koios tip block_no")
    }

    /// Query the current protocol parameters
    ///
    /// - Returns: The current protocol parameters, fetched without the cache.
    /// - Throws: CardanoChainError if the query fails
    public func queryCurrentProtocolParams() async throws -> ProtocolParameters {
        do {
            let response = try await api.client.cliProtocolParams()
            let protocolParams = try response.ok.body.json
            return try Self.decodeProtocolParameters(from: protocolParams)
        } catch let error as CardanoChainError {
            throw error
        } catch {
            throw CardanoChainError.koiosError("Failed to get protocol parameters: \(error)")
        }
    }

    /// Converts the raw `cli_protocol_params` payload into ``ProtocolParameters``.
    ///
    /// Koios leaves this endpoint untyped (`type: object`), so the generated client hands back an
    /// `OpenAPIObjectContainer`. That is a Swift struct, not a Foundation container, and passing
    /// it to `JSONSerialization.data(withJSONObject:)` raises an uncatchable `NSInvalidArgumentException`
    /// ("Invalid top-level type in JSON write"). Re-encoding it with `JSONEncoder` yields the
    /// cardano-cli style JSON that ``ProtocolParameters`` knows how to decode, and every failure
    /// surfaces as a thrown ``CardanoChainError`` instead of a crash.
    static func decodeProtocolParameters(
        from params: Components.Schemas.CliProtocolParams
    ) throws -> ProtocolParameters {
        func require<T>(_ value: T?, _ name: String) throws -> T {
            try LedgerValues.required(value, "Koios protocol parameter \(name)")
        }
        // Koios's client reads each ratio as the exact decimal Koios sent.
        func unit(_ value: Decimal?, _ name: String) throws -> UnitInterval {
            try LedgerValues.unitInterval(try require(value, name), "Koios protocol parameter \(name)")
        }
        func nonNegative(_ value: Decimal?, _ name: String) throws -> NonNegativeInterval {
            try LedgerValues.nonNegativeInterval(try require(value, name), "Koios protocol parameter \(name)")
        }
        func int<T: FixedWidthInteger>(_ value: UInt64?, _ name: String) throws -> T {
            try LedgerValues.integer(try require(value, name), as: T.self, "Koios protocol parameter \(name)")
        }
        // Each language's full parameter list, as cardano-cli prints it.
        let models = try require(params.costModels, "costModels").additionalProperties
        func model(_ name: String) throws -> [Int64] { try require(models[name], "costModels \(name)") }
        let dvt = try require(params.dRepVotingThresholds, "dRepVotingThresholds")
        let pvt = try require(params.poolVotingThresholds, "poolVotingThresholds")
        let prices = try require(params.executionUnitPrices, "executionUnitPrices")
        let block = try require(params.maxBlockExecutionUnits, "maxBlockExecutionUnits")
        let tx = try require(params.maxTxExecutionUnits, "maxTxExecutionUnits")
        let version = try require(params.protocolVersion, "protocolVersion")

        return ProtocolParameters(
            collateralPercentage: try int(params.collateralPercentage, "collateralPercentage"),
            committeeMaxTermLength: try int(params.committeeMaxTermLength, "committeeMaxTermLength"),
            committeeMinSize: try int(params.committeeMinSize, "committeeMinSize"),
            costModels: ProtocolParametersCostModels(
                PlutusV1: try model("PlutusV1"), PlutusV2: try model("PlutusV2"), PlutusV3: try model("PlutusV3")),
            dRepActivity: try int(params.dRepActivity, "dRepActivity"),
            dRepDeposit: try int(params.dRepDeposit, "dRepDeposit"),
            dRepVotingThresholds: DRepVotingThresholds(
                committeeNoConfidence: try unit(dvt.committeeNoConfidence, "dRepVotingThresholds.committeeNoConfidence"),
                committeeNormal: try unit(dvt.committeeNormal, "dRepVotingThresholds.committeeNormal"),
                hardForkInitiation: try unit(dvt.hardForkInitiation, "dRepVotingThresholds.hardForkInitiation"),
                motionNoConfidence: try unit(dvt.motionNoConfidence, "dRepVotingThresholds.motionNoConfidence"),
                ppEconomicGroup: try unit(dvt.ppEconomicGroup, "dRepVotingThresholds.ppEconomicGroup"),
                ppGovGroup: try unit(dvt.ppGovGroup, "dRepVotingThresholds.ppGovGroup"),
                ppNetworkGroup: try unit(dvt.ppNetworkGroup, "dRepVotingThresholds.ppNetworkGroup"),
                ppTechnicalGroup: try unit(dvt.ppTechnicalGroup, "dRepVotingThresholds.ppTechnicalGroup"),
                treasuryWithdrawal: try unit(dvt.treasuryWithdrawal, "dRepVotingThresholds.treasuryWithdrawal"),
                updateToConstitution: try unit(dvt.updateToConstitution, "dRepVotingThresholds.updateToConstitution")
            ),
            executionUnitPrices: ExecutionUnitPrices(
                priceMemory: try nonNegative(prices.priceMemory, "executionUnitPrices.priceMemory"),
                priceSteps: try nonNegative(prices.priceSteps, "executionUnitPrices.priceSteps")
            ),
            govActionDeposit: try int(params.govActionDeposit, "govActionDeposit"),
            govActionLifetime: try int(params.govActionLifetime, "govActionLifetime"),
            maxBlockBodySize: try int(params.maxBlockBodySize, "maxBlockBodySize"),
            maxBlockExecutionUnits: ProtocolParametersExecutionUnits(
                memory: try int(block.memory, "maxBlockExecutionUnits.memory"),
                steps: try int(block.steps, "maxBlockExecutionUnits.steps")
            ),
            maxBlockHeaderSize: try int(params.maxBlockHeaderSize, "maxBlockHeaderSize"),
            maxCollateralInputs: try int(params.maxCollateralInputs, "maxCollateralInputs"),
            maxTxExecutionUnits: ProtocolParametersExecutionUnits(
                memory: try int(tx.memory, "maxTxExecutionUnits.memory"),
                steps: try int(tx.steps, "maxTxExecutionUnits.steps")
            ),
            maxTxSize: try int(params.maxTxSize, "maxTxSize"),
            maxValueSize: try int(params.maxValueSize, "maxValueSize"),
            minFeeRefScriptCostPerByte: try params.minFeeRefScriptCostPerByte.map {
                try LedgerValues.nonNegativeInterval($0, "Koios protocol parameter minFeeRefScriptCostPerByte")
            },
            minPoolCost: try int(params.minPoolCost, "minPoolCost"),
            monetaryExpansion: try unit(params.monetaryExpansion, "monetaryExpansion"),
            poolPledgeInfluence: try nonNegative(params.poolPledgeInfluence, "poolPledgeInfluence"),
            poolRetireMaxEpoch: try int(params.poolRetireMaxEpoch, "poolRetireMaxEpoch"),
            poolVotingThresholds: ProtocolParametersPoolVotingThresholds(
                committeeNoConfidence: try unit(pvt.committeeNoConfidence, "poolVotingThresholds.committeeNoConfidence"),
                committeeNormal: try unit(pvt.committeeNormal, "poolVotingThresholds.committeeNormal"),
                hardForkInitiation: try unit(pvt.hardForkInitiation, "poolVotingThresholds.hardForkInitiation"),
                motionNoConfidence: try unit(pvt.motionNoConfidence, "poolVotingThresholds.motionNoConfidence"),
                ppSecurityGroup: try unit(pvt.ppSecurityGroup, "poolVotingThresholds.ppSecurityGroup")
            ),
            protocolVersion: ProtocolParametersProtocolVersion(
                major: try int(version.major, "protocolVersion.major"),
                minor: try int(version.minor, "protocolVersion.minor")
            ),
            stakeAddressDeposit: try int(params.stakeAddressDeposit, "stakeAddressDeposit"),
            stakePoolDeposit: try int(params.stakePoolDeposit, "stakePoolDeposit"),
            stakePoolTargetNum: try int(params.stakePoolTargetNum, "stakePoolTargetNum"),
            treasuryCut: try unit(params.treasuryCut, "treasuryCut"),
            txFeeFixed: try int(params.txFeeFixed, "txFeeFixed"),
            txFeePerByte: try int(params.txFeePerByte, "txFeePerByte"),
            utxoCostPerByte: try int(params.utxoCostPerByte, "utxoCostPerByte")
        )
    }

    // MARK: - Private methods

    // MARK: - Private Helper Methods

    /// The script of a `reference_script` field.
    ///
    /// Koios gives a Plutus script as `bytes` and a native one as JSON in `value`. An unusual
    /// encoding of a native script has another hash than its JSON gives; the transaction that
    /// made `output` has the script as it was written.
    ///
    /// - Throws: ``UnreadableScript`` when neither gives a script with the hash listed.
    private func script(
        from listed: Components.Schemas.UtxoInfosPayload.ReferenceScriptPayload,
        of output: TransactionInput
    ) async throws -> ScriptType {
        guard let hash = listed.hash else {
            throw UnreadableScript(hash: "of \(output)", reason: "Koios gives no hash to check it by")
        }
        func bytes() throws -> Data {
            try LedgerValues.hexBytes(
                LedgerValues.required(listed.bytes, "Koios reference script bytes"), "Koios reference script bytes")
        }
        return try await ReferenceScripts.script(
            hash: hash, of: output,
            listed: {
                let script: ScriptType
                switch try LedgerValues.required(listed._type, "Koios reference script type") {
                case "plutusV1": script = .plutusV1Script(PlutusV1Script(data: try bytes()))
                case "plutusV2": script = .plutusV2Script(PlutusV2Script(data: try bytes()))
                case "plutusV3": script = .plutusV3Script(PlutusV3Script(data: try bytes()))
                default:
                    return try ReferenceScripts.nativeScript(
                        json: LedgerValues.required(listed.value, "Koios native script value"), hash: hash)
                }
                return try LedgerValues.checkedScript(script, hash: hash, "Koios reference script")
            },
            transactionCBOR: { try await readTransactionCBOR(hash: $0) })
    }

    // MARK: - ChainContext methods

    /// Gets the UTxOs for a given address.
    ///
    /// This implementation follows the Python reference implementation from pycardano_chain_contexts.
    /// See: /Users/hadderley/Projects/pycardano_chain_contexts/pycardano_chain_contexts/pccontext/backend/koios.py
    ///
    /// - Parameter address: The address to get the `UTxO`s for.
    /// - Returns: A list of `UTxO`s.
    /// - Throws: ``IncompleteListError`` with the other outputs when a reference script
    ///   cannot be read, neither as listed nor from its transaction.
    ///
    /// While Koios answers 429, too many requests, this waits and asks again. When that does
    /// not help, the context stops waiting for 120 seconds. All calls share this: one made in
    /// that time throws at its first 429, until a request succeeds.
    public func utxos(address: SwiftCardanoCore.Address) async throws -> [UTxO] {
        // Each script that the list does not give right takes a request of its own.
        try await RateLimitMiddleware.waiting {
            try await DeepStack.run { try await readUTxOs(address: address) }
        }
    }

    private func readUTxOs(address: SwiftCardanoCore.Address) async throws -> [UTxO] {
        let bech32 = try address.toBech32()

        do {
            // Koios ignores a `Range` or offset here, so each page continues from the last
            // output. That also keeps outputs from being missed when others are spent meanwhile.
            let results = try await allRows(
                "Koios UTxOs of \(bech32)", order: "tx_hash,tx_index",
                next: { _, last in
                    let hash = try LedgerValues.hash(
                        hex: LedgerValues.required(last.txHash, "Koios UTxO tx_hash"),
                        as: TransactionId.self, "Koios UTxO tx_hash"
                    ).payload.toHex
                    let index = try LedgerValues.integer(
                        LedgerValues.required(last.txIndex, "Koios UTxO tx_index"), as: UInt16.self, "Koios output index")
                    return ("or", "(tx_hash.gt.\(hash),and(tx_hash.eq.\(hash),tx_index.gt.\(index)))")
                }
            ) {
                try await api.client.addressUtxos(
                    Operations.AddressUtxos.Input(
                        // `_extended` is required for Koios to populate `asset_list` and
                        // the inline datum body; without it native tokens are omitted.
                        body: Components.RequestBodies.PaymentAddressesWithExtended
                            .json(.init(_addresses: [bech32], _extended: true))
                    )
                ).ok.body.json
            }
            var utxos: [UTxO] = []

            let inputs = try results.map { result in
                TransactionInput(
                    transactionId: try TransactionId(
                        from: .string(try LedgerValues.required(result.txHash, "Koios UTxO tx_hash"))
                    ),
                    index: try LedgerValues.integer(
                        LedgerValues.required(result.txIndex, "Koios UTxO tx_index"), "Koios output index")
                )
            }
            /// What a script is read under; one without a hash is of its output alone.
            func key(_ row: Int) -> String? {
                results[row].referenceScript.map { $0.hash ?? "\(inputs[row])" }
            }
            let carriers = Dictionary(
                results.indices.compactMap { row in key(row).map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
            let scripts = try await referenceScripts.readAll(Array(carriers.keys)) { key in
                let row = try LedgerValues.required(carriers[key], "output of script \(key)")
                return try await self.script(
                    from: LedgerValues.required(results[row].referenceScript, "script \(key)"), of: inputs[row])
            }
            var unreadable: [UnreadableItem] = []

            for (row, (result, txIn)) in zip(results, inputs).enumerated() {
                let scriptKey = key(row)
                if let failure = scriptKey.flatMap({ scripts.unreadable[$0] }) {
                    unreadable.append(UnreadableItem(id: "\(txIn)", reason: failure.description))
                    continue
                }

                var lovelaceAmount: UInt64? = nil
                var multiAssets = MultiAsset([:])

                // Koios returns `value` as a string holding the total lovelace on the UTxO
                if let valueStr = result.value {
                    lovelaceAmount = try LedgerValues.integer(text: valueStr, "Koios UTxO value")
                }

                // Multi-assets are returned separately in `asset_list`
                if let assetList = result.assetList {
                    for asset in assetList {
                        guard let policyIdStr = asset.policyId,
                            let assetNameStr = asset.assetName,
                            let quantityStr = asset.quantity
                        else {
                            throw CardanoChainError.koiosError("Koios asset entry is missing its policy, name or quantity")
                        }

                        let policyId = try LedgerValues.hash(hex: policyIdStr, as: ScriptHash.self, "Koios ScriptHash")
                        let assetName = try LedgerValues.assetName(hex: assetNameStr, "Koios asset name")

                        if multiAssets[policyId] == nil {
                            multiAssets[policyId] = Asset([:])
                        }
                        multiAssets[policyId]?[assetName] = try LedgerValues.outputQuantity(text: quantityStr, "Koios asset quantity")
                    }
                }

                let amount = Value(
                    coin: BigInt(try LedgerValues.required(lovelaceAmount, "Koios UTxO value")),
                    multiAsset: multiAssets
                )

                var datumHash: DatumHash? = nil
                var datumOption: DatumOption? = nil
                var script: ScriptType? = nil

                if let datumHashValue = result.datumHash, result.inlineDatum == nil {
                    datumHash = try LedgerValues.hash(hex: datumHashValue, as: DatumHash.self, "Koios DatumHash")
                }

                if let inlineDatumBytes = result.inlineDatum?.bytes {
                    let datumData = try LedgerValues.hexBytes(inlineDatumBytes, "Koios inline datum")
                    // Parse as PlutusData first, then wrap in DatumOption
                    let plutusData = try PlutusData.fromCBOR(data: datumData)
                    datumOption = DatumOption(datum: plutusData)
                }

                if let scriptKey {
                    script = try LedgerValues.required(scripts.scripts[scriptKey], "Koios reference script \(scriptKey)")
                }

                let address = try Address(
                    from: .string(try LedgerValues.required(result.address, "Koios UTxO address")))
                let txOut = TransactionOutput(
                    address: address,
                    amount: amount,
                    datumHash: datumHash,
                    datumOption: datumOption,
                    script: script
                )

                utxos.append(UTxO(input: txIn, output: txOut))
            }

            guard unreadable.isEmpty else {
                throw IncompleteListError(list: "Koios UTxOs of \(bech32)", readable: utxos, unreadable: unreadable)
            }
            return utxos
        } catch let error as IncompleteListError<UTxO> {
            throw error
        } catch {
            throw CardanoChainError.koiosError("Failed to get UTxOs: \(error)")
        }
    }

    /// Get the UTxO for a specific transaction input.
    ///
    /// - Parameter input: A transaction input identifying the UTxO by transaction hash and output index.
    /// - Returns: A tuple of the UTxO and a boolean indicating whether it has been spent,
    ///   or `nil` if the UTxO cannot be found. Koios returns UTxOs regardless of spent status,
    ///   so `isSpent` is accurate when a result is returned.
    /// - Throws: `CardanoChainError.koiosError` if the query fails.
    public func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        try await DeepStack.run { try await readUTxO(input: input) }
    }

    private func readUTxO(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        let txRef = input.description  // "<txhash>#<index>"

        let response = try await api.client.utxoInfo(
            Operations.UtxoInfo.Input(
                body: Components.RequestBodies.UtxoRefsWithExtended.json(
                    .init(_utxoRefs: [txRef], _extended: true)
                )
            )
        )

        do {
            let results = try response.ok.body.json

            // Only the row for the output asked about counts.
            var matched: (row: Int, TransactionInput, String)?
            for (position, row) in results.enumerated() {
                guard let txHashStr = row.txHash, let txIndex = row.txIndex, let addressStr = row.address else {
                    continue
                }
                let txIn = TransactionInput(
                    transactionId: try LedgerValues.hash(hex: txHashStr, as: TransactionId.self, "Koios TransactionId"),
                    index: try LedgerValues.integer(txIndex, as: UInt16.self, "Koios output index")
                )
                if txIn == input {
                    matched = (position, txIn, addressStr)
                    break
                }
            }
            guard let (position, txIn, addressStr) = matched else {
                return nil
            }
            let result = results[position]

            let isSpent = result.isSpent ?? false

            var lovelaceAmount: UInt64? = nil
            var multiAssets = MultiAsset([:])

            // Parse lovelace from value field
            if let valueStr = result.value {
                lovelaceAmount = try LedgerValues.integer(text: valueStr, "Koios UTxO value")
            }

            // Parse multi-assets from asset_list
            if let assetList = result.assetList {
                for asset in assetList {
                    guard let policyIdStr = asset.policyId,
                        let assetNameStr = asset.assetName,
                        let quantityStr = asset.quantity
                    else {
                        throw CardanoChainError.koiosError("Koios asset entry is missing its policy, name or quantity")
                    }

                    let policyId = try LedgerValues.hash(hex: policyIdStr, as: ScriptHash.self, "Koios ScriptHash")
                    let assetName = try LedgerValues.assetName(hex: assetNameStr, "Koios asset name")

                    if multiAssets[policyId] == nil {
                        multiAssets[policyId] = Asset([:])
                    }
                    multiAssets[policyId]?[assetName] = try LedgerValues.outputQuantity(text: quantityStr, "Koios asset quantity")
                }
            }

            let amount = Value(
                coin: BigInt(try LedgerValues.required(lovelaceAmount, "Koios UTxO value")),
                multiAsset: multiAssets
            )

            var datumHash: DatumHash? = nil
            var datumOption: DatumOption? = nil
            var script: ScriptType? = nil

            if let datumHashValue = result.datumHash, result.inlineDatum == nil {
                datumHash = try LedgerValues.hash(hex: datumHashValue, as: DatumHash.self, "Koios DatumHash")
            }

            if let inlineDatumBytes = result.inlineDatum?.bytes {
                let datumData = try LedgerValues.hexBytes(inlineDatumBytes, "Koios inline datum")
                let plutusData = try PlutusData.fromCBOR(data: datumData)
                datumOption = DatumOption(datum: plutusData)
            }

            if let referenceScript = result.referenceScript {
                script = try await NoAnswer.unwrapped { try await self.script(from: referenceScript, of: txIn) }
            }

            let address = try Address(from: .string(addressStr))
            let txOut = TransactionOutput(
                address: address,
                amount: amount,
                datumHash: datumHash,
                datumOption: datumOption,
                script: script
            )

            return (UTxO(input: txIn, output: txOut), isSpent)
        } catch let error as CardanoChainError {
            throw error
        } catch {
            throw CardanoChainError.koiosError("Failed to get UTxO: \(error)")
        }
    }

    /// Submit a transaction to the blockchain.
    /// - Parameter cbor: The serialized transaction to be submitted.
    /// - Returns: The transaction hash.
    /// - Throws: `CardanoChainError.koiosError` if the transaction cannot be submitted.
    public func submitTxCBOR(cbor: Data) async throws -> String {
        let response = try await api.client.submittx(
            Operations.Submittx
                .Input(
                    body: Components.RequestBodies.Txbin.applicationCbor(HTTPBody(cbor))
                )
        )

        switch response {
        case .accepted(let acceptedResponse):
            let result: String
            do {
                result = try acceptedResponse.body.json
            } catch {
                throw CardanoChainError.koiosError("Failed to parse submit response: \(error)")
            }
            // The id is the submitted transaction's own; Koios's echo must agree.
            return try LedgerValues.submittedTransactionId(echoed: result, cbor: cbor, "Koios submittx")
        default:
            throw CardanoChainError.transactionFailed("Failed to submit transaction: \(response)")
        }
    }

    /// Evaluate execution units of a transaction.
    /// - Parameter cbor: The serialized transaction to be evaluated.
    /// - Returns: A dictionary mapping redeemer strings to execution units.
    /// - Throws: `CardanoChainError.koiosError` if the evaluation fails.
    public func evaluateTxCBOR(cbor: Data) async throws -> [String: ExecutionUnits] {
        let result = try await api.client.ogmios(
            Operations.Ogmios.Input(
                body: Components.RequestBodies.Ogmios.json(
                    .init(
                        jsonrpc: "2.0",
                        method: .evaluateTransaction,
                        params: .init(unvalidatedValue: [
                            "transaction": [
                                "cbor": cbor.toHex
                            ]
                        ])
                    ))
            )
        )

        var budgets: [(key: String, units: ExecutionUnits)] = []

        switch result {
        case .ok(let okResponse):
            do {
                let body = try okResponse.body.json.value
                // A JSON-RPC failure, or any body that is not a list of
                // results, is a failed evaluation, never an empty success.
                if let error = body["error"], let error {
                    throw CardanoChainError.transactionFailed("Koios evaluation failed: \(String(describing: error))")
                }
                guard let evaluationResults = body["result"] as? [[String: Any]] else {
                    throw CardanoChainError.koiosError("Unexpected evaluation response: \(body)")
                }
                for evaluationResult in evaluationResults {
                    guard let validator = evaluationResult["validator"] as? [String: Any],
                        let purpose = validator["purpose"] as? String,
                        let index = validator["index"] as? Int,
                        let budget = evaluationResult["budget"] as? [String: Any],
                        let memory = budget["memory"] as? Int,
                        let cpu = budget["cpu"] as? Int
                    else {
                        throw CardanoChainError.koiosError("Unreadable evaluation entry: \(evaluationResult)")
                    }
                    // Ogmios purpose names, keyed the way the transaction builder looks them up.
                    let key = try LedgerValues.redeemerKey(purpose: purpose, index: index, "Koios evaluation")

                    budgets.append((key, try LedgerValues.executionUnits(
                        mem: memory, steps: cpu, "Koios evaluation \(key)")))
                }
            } catch let error as CardanoChainError {
                throw error
            } catch {
                throw CardanoChainError.koiosError("Failed to parse evaluation response: \(error)")
            }
        default:
            throw CardanoChainError.koiosError("Failed to evaluate TxCBOR: \(result)")
        }
        return try LedgerValues.completeEvaluation(budgets, of: cbor, "Koios evaluation")
    }

    /// Get the stake address information.
    /// - Parameter address: The stake address.
    /// - Returns: A list of `StakeAddressInfo` object.
    /// - Throws: `CardanoChainError.koiosError` if the stake address info cannot be fetched.
    public func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        let response = try await api.client.accountInfo(
            Operations.AccountInfo.Input(
                body: Components.RequestBodies.StakeAddresses
                    .json(.init(_stakeAddresses: [address.toBech32()]))
            )
        )

        do {
            let stakeInfoArray = try response.ok.body.json
            var result: [StakeAddressInfo] = []

            for stakeInfo in stakeInfoArray {
                // An account can be registered but not delegated to a pool and/or DRep, in which
                // case Koios returns null/empty for those fields. Parse only when present —
                // `PoolOperator(from: "")` / `DRep(from: "")` would otherwise throw and fail the
                // whole read for every un-delegated account.
                let delegatedPool = stakeInfo.delegatedPool.flatMap { $0.isEmpty ? nil : $0 }
                let delegatedDrep = stakeInfo.delegatedDrep.flatMap { $0.isEmpty ? nil : $0 }
                let info = StakeAddressInfo(
                    active: stakeInfo.status == .registered,
                    address: try LedgerValues.required(stakeInfo.stakeAddress, "Koios account stake_address"),
                    rewardAccountBalance: try LedgerValues.integer(
                        text: LedgerValues.required(stakeInfo.rewardsAvailable, "Koios rewards_available"),
                        "Koios rewards_available"),
                    stakeDelegation: try delegatedPool.map { try PoolOperator(from: $0) },
                    voteDelegation: try delegatedDrep.map { try DRep(from: $0) }
                )
                result.append(info)
            }

            return result
        } catch {
            throw CardanoChainError.koiosError("Failed to get accountInfo: \(error)")
        }
    }

    /// Get the list of stake pools
    ///
    /// - Returns: The IDs of the pools that are registered, including those due to retire.
    ///   Koios lists retired pools too; they are left out.
    public func stakePools() async throws -> [PoolOperator] {
        do {
            let poolList = try await allRows("Koios stake pools", order: "pool_id_bech32") {
                try await api.client.poolList(
                    Operations.PoolList.Input(query: .init(select: ["pool_id_bech32", "pool_status"]))
                ).ok.body.json
            }
            return try poolList.filter { $0.poolStatus != .retired }.map {
                try PoolOperator(from: LedgerValues.required($0.poolIdBech32, "Koios pool_id_bech32"))
            }
        } catch {
            throw CardanoChainError.koiosError("Failed to get stake pools: \(error)")
        }
    }

    /// Get all addresses holding a specific asset.
    /// - Parameters:
    ///   - assetPolicy: The asset policy ID.
    ///   - assetName: The asset name (optional).
    /// - Returns: An `AssetAddresses` object containing the addresses holding the asset.
    /// - Throws: `CardanoChainError.koiosError` if the asset addresses cannot be fetched.
    public func assetAddresses(assetPolicy: String, assetName: String? = nil) async throws
        -> Components.Schemas.AssetAddresses
    {
        do {
            return try await allRows("Koios addresses of asset \(assetPolicy)", order: "payment_address") {
                try await api.client.assetAddresses(
                    Operations.AssetAddresses.Input(
                        query: .init(
                            _assetPolicy: assetPolicy,
                            _assetName: assetName,
                        )
                    )
                ).ok.body.json
            }
        } catch {
            throw CardanoChainError.koiosError("Failed to get asset addresses: \(error)")
        }
    }

    public func poolInfo(poolIds: [String]) async throws -> Components.Schemas.PoolInfo {
        let response = try await api.client.poolInfo(
            Operations.PoolInfo.Input(
                body: .json(
                    .init(
                        _poolBech32Ids: poolIds
                    ))
            )
        )

        do {
            let poolInfos = try response.ok.body.json
            return poolInfos
        } catch {
            throw CardanoChainError.koiosError("Failed to get pool info: \(error)")
        }
    }

    /// Get the KES period information for a stake pool.
    ///
    /// Retrieves operational certificate counter information from Koios pool info endpoint.
    /// This is useful for stake pool operators to determine when to rotate their operational certificates.
    ///
    /// - Parameters:
    ///   - pool: The pool operator identifier. **Required** for Koios backend.
    ///   - opCert: The local operational certificate file. If provided, includes on-disk certificate details.
    /// - Returns: A `KESPeriodInfo` containing certificate counter information.
    /// - Throws: `CardanoChainError.invalidArgument` if pool is not provided.
    /// - Throws: `CardanoChainError.koiosError` if pool info cannot be retrieved.
    ///
    /// ## Example
    /// ```swift
    /// let pool = try PoolOperator(from: "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy")
    /// let kesInfo = try await chainContext.kesPeriodInfo(pool: pool, opCert: nil)
    /// print("Next cert counter should be: \(kesInfo.nextChainOpCertCount ?? 0)")
    /// ```
    public func kesPeriodInfo(pool: PoolOperator?, opCert: OperationalCertificate? = nil)
        async throws -> KESPeriodInfo
    {
        guard let pool = pool else {
            throw CardanoChainError.invalidArgument("Pool operator must be provided")
        }

        let poolInfoResponse = try await api.client.poolInfo(
            Operations.PoolInfo.Input(
                body: .json(
                    .init(
                        _poolBech32Ids: [pool.id(.bech32)]
                    ))
            )
        )

        let poolInfo = try poolInfoResponse.ok.body.json.first

        guard let opCertCounter = poolInfo?.opCertCounter else {
            throw CardanoChainError.koiosError(
                "Failed to get opCertCounter from pool info: \(String(describing: poolInfo))"
            )
        }

        let onChainOpCertCount: Int = try opCertCounter.checked("Koios op_cert_counter")
        let nextChainOpCertCount = try LedgerValues.nextOpCertCount(after: onChainOpCertCount, "Koios op_cert_counter")

        if let opCert = opCert {
            let onDiskOpCertCount: Int = try opCert.sequenceNumber.checked("operational certificate sequence number")
            let onDiskKESStart: Int = try opCert.kesPeriod.checked("operational certificate KES period")

            return KESPeriodInfo(
                onChainOpCertCount: onChainOpCertCount,
                onDiskOpCertCount: onDiskOpCertCount,
                nextChainOpCertCount: nextChainOpCertCount,
                onDiskKESStart: onDiskKESStart
            )
        }

        return KESPeriodInfo(
            onChainOpCertCount: onChainOpCertCount,
            nextChainOpCertCount: nextChainOpCertCount,
        )
    }

    /// Get the stake pool information.
    ///
    /// Off-chain metadata problems (unreachable URL, or a document that no longer
    /// matches the registered hash) are tolerated: the on-chain parameters are still
    /// returned, with the registered metadata URL and hash.
    /// - Parameter poolId: The pool ID (Bech32).
    /// - Returns: `StakePoolInfo` object.
    /// - Throws: `CardanoChainError.koiosError` if the pool info cannot be fetched.
    public func stakePoolInfo(poolId: String) async throws -> StakePoolInfo {
        try await stakePoolInfo(poolId: poolId, strict: false)
    }

    /// Get the stake pool information.
    /// - Parameters:
    ///   - poolId: The pool ID (Bech32).
    ///   - strict: When `true`, the pool's off-chain metadata is downloaded and its
    ///     hash verified, and a hash mismatch is fatal. When `false`, metadata
    ///     problems are tolerated and the on-chain parameters are still returned.
    /// - Returns: `StakePoolInfo` object.
    /// - Throws: `CardanoChainError.koiosError` if the pool info cannot be fetched.
    public func stakePoolInfo(poolId: String, strict: Bool) async throws -> StakePoolInfo {
        let poolInfoResponse = try await api.client.poolInfo(
            Operations.PoolInfo.Input(
                body: .json(
                    .init(
                        _poolBech32Ids: [poolId]
                    ))
            )
        )

        guard let pool = try poolInfoResponse.ok.body.json.first else {
            throw CardanoChainError.koiosError("Pool not found")
        }

        // Map relays
        let relays: [SwiftCardanoCore.Relay] =
            try pool.relays?.map { relay in
                let port: Int? = try relay.port.map { try LedgerValues.integer($0, as: Int.self, "Koios relay port") }
                return try LedgerValues.relay(
                    port: port, ipv4: relay.ipv4, ipv6: relay.ipv6,
                    dnsName: relay.dns, srvName: relay.srv, "Koios pool relay")
            } ?? []

        // Koios's client reads the margin as the exact decimal Koios sent.
        // Every registered pool has a margin; a missing one is not 0.
        let margin = try LedgerValues.unitInterval(
            LedgerValues.required(pool.margin, "Koios pool margin"), "Koios pool margin")

        let poolOperator = try PoolOperator(from: poolId)
        let vrfKeyHash = try LedgerValues.hash(
            hex: LedgerValues.required(pool.vrfKeyHash, "Koios pool vrf_key_hash"), as: VrfKeyHash.self,
            "Koios pool vrf_key_hash")
        let rewardAddr = pool.rewardAddr ?? ""
        let rewardAddress = try Address(from: .string(rewardAddr))
        let rewardAccount = RewardAccountHash(payload: rewardAddress.toBytes())
        let poolOwnersList: [VerificationKeyHash] = try (pool.owners ?? []).map { ownerBech32 in
            let ownerAddr = try Address(from: .string(ownerBech32))
            switch ownerAddr.stakingPart {
            case .verificationKeyHash(let vkh):
                return VerificationKeyHash(payload: vkh.payload)
            default:
                switch ownerAddr.paymentPart {
                case .verificationKeyHash(let vkh):
                    return VerificationKeyHash(payload: vkh.payload)
                case .scriptHash(let sh):
                    return VerificationKeyHash(payload: sh.payload)
                case nil:
                    return VerificationKeyHash(payload: Data())
                }
            }
        }
        let poolOwners = ListOrOrderedSet<VerificationKeyHash>.list(poolOwnersList)

        // Pool metadata. The on-chain url + hash are always kept; `strict` only
        // governs verification of the off-chain document.
        var poolMetadata: PoolMetadata? = nil
        if pool.metaUrl != nil || pool.metaHash != nil {
            let url = try LedgerValues.url(
                LedgerValues.required(pool.metaUrl, "Koios pool meta_url"), "Koios pool meta_url")
            let hash = try LedgerValues.poolMetadataHash(
                hex: LedgerValues.required(pool.metaHash, "Koios pool meta_hash"), "Koios pool meta_hash")
            poolMetadata = try await PoolMetadataDownload.metadata(url: url, hash: hash, strict: strict)
        }

        let params = PoolParams(
            poolOperator: poolOperator.poolKeyHash,
            vrfKeyHash: vrfKeyHash,
            pledge: try LedgerValues.integer(text: LedgerValues.required(pool.pledge, "Koios pool pledge"), "Koios pool pledge"),
            cost: try LedgerValues.integer(
                text: LedgerValues.required(pool.fixedCost, "Koios pool fixed_cost"), "Koios pool fixed_cost"),
            margin: margin,
            rewardAccount: rewardAccount,
            poolOwners: poolOwners,
            relays: relays,
            poolMetadata: poolMetadata
        )

        let livePledge: UInt? = try pool.livePledge.map { try LedgerValues.integer(text: $0, "Koios live_pledge") }
        let liveStake: UInt? = try pool.liveStake.map { try LedgerValues.integer(text: $0, "Koios live_stake") }
        let activeStake: UInt? = try pool.activeStake.map { try LedgerValues.integer(text: $0, "Koios active_stake") }
        let activeSize: Decimal? = pool.sigma
        let opcertCounter: UInt? = try pool.opCertCounter.map { try LedgerValues.integer($0, "Koios op_cert_counter") }

        // Map pool status from Koios pool_status field
        let status: PoolStatus?
        switch pool.poolStatus {
        case .registered:
            status = .registered
        case .retiring:
            // A retiring pool with no retiring epoch is not "registered".
            status = .retiring(epoch: try LedgerValues.required(pool.retiringEpoch, "Koios retiring_epoch")
                .checked("Koios retiring_epoch"))
        case .retired:
            status = .retired
        case nil:
            status = nil
        }

        return StakePoolInfo(
            poolParams: params,
            livePledge: livePledge,
            liveStake: liveStake,
            activeStake: activeStake,
            activeSize: activeSize,
            opcertCounter: opcertCounter,
            status: status
        )
    }

    /// Get the treasury balance.
    /// - Returns: The current balance of the treasury as a `Coin` object.
    /// - Throws: An error if the treasury balance cannot be retrieved.
    public func treasury() async throws -> Coin {
        let totalsResponse = try await api.client.totals(
            .init(
                query: .init(
                    _epochNo: String(self.epoch())
                )
            )
        )

        let totalsPayload = try totalsResponse.ok.body.json

        guard totalsPayload.count == 1 else {
            throw CardanoChainError.koiosError(
                "Unexpected response format for totals endpoint: expected 1 item, got \(totalsPayload.count)"
            )
        }

        guard let treasuryStr = totalsPayload[0].treasury else {
            throw CardanoChainError.koiosError("Treasury balance is missing in totals response")
        }

        guard let treasuryInt = UInt64(treasuryStr) else {
            throw CardanoChainError.valueError("Failed to parse treasury balance")
        }

        return Coin(treasuryInt)
    }

    /// Get the DRep information.
    /// - Parameter drep: The `DRep` object.
    /// - Returns: The `DRepInfo` object containing information about the DRep.
    public func drepInfo(drep: DRep) async throws -> DRepInfo {
        let drepId = try drep.id((.bech32, .cip129))
        let response = try await api.client.drepInfo(
            body: .json(.init(_drepIds: [drepId]))
        )
        let payload = try response.ok.body.json

        guard let info = payload.first else {
            return DRepInfo(
                active: false,
                drep: drep,
                anchor: nil,
                deposit: nil,
                stake: Coin(0),
                expiry: nil,
                status: .notRegistered
            )
        }

        let active = info.active ?? false
        let status: DRepStatus?

        switch info.drepStatus {
            case .registered:
                status = .registered
            case .deregistered:
                status = .retired
            case .notRegistered:
                status = .notRegistered
            default:
                status = nil
        }

        let stake: Coin = try LedgerValues.integer(
            text: LedgerValues.required(info.amount, "Koios DRep amount"), "Koios DRep amount")
        let deposit: Coin? = try info.deposit.map { try LedgerValues.integer(text: $0, "Koios DRep deposit") }
        let expiry: UInt64? = try info.expiresEpochNo.map { try $0.checked("Koios DRep expires_epoch_no") }

        let anchor = try LedgerValues.optionalAnchor(
            url: info.metaUrl, hash: info.metaHash, "Koios DRep anchor")

        return DRepInfo(
            active: active,
            drep: drep,
            anchor: anchor,
            deposit: deposit,
            stake: stake,
            expiry: expiry,
            status: status
        )
    }

    /// Get the governance action information for a given governance action ID.
    /// - Parameter govActionID: The identifier of the governance action.
    /// - Returns: The `GovActionInfo` object containing information about the governance action.
    public func govActionInfo(govActionID: GovActionID) async throws -> GovActionInfo {
        do {
            let proposalRef = try govActionID.id()
            let proposals = try await allProposals()
            let txHash = govActionID.transactionID.payload.toHex.lowercased()
            let proposalIndex = Int(govActionID.govActionIndex)

            guard
                let proposal = proposals.first(where: {
                    if $0.proposalId == proposalRef {
                        return true
                    }

                    let proposalTxHash = $0.proposalTxHash?.lowercased()
                    let idx = $0.proposalIndex.flatMap { Int(exactly: $0) }

                    return proposalTxHash == txHash && idx == proposalIndex
                })
            else {
                throw CardanoChainError.valueError("Governance action not found: \(govActionID)")
            }

            let govAction = try parseKoiosGovAction(proposal.proposalDescription)

            return GovActionInfo(
                govActionId: govActionID,
                govAction: govAction,
                proposedIn: try proposal.proposedEpoch.map { try $0.checked("Koios proposed_epoch") },
                expiresAfter: try proposal.expiration.map { try $0.checked("Koios expiration") },
                ratifiedEpoch: try proposal.ratifiedEpoch.map { try $0.checked("Koios ratified_epoch") },
                enactedEpoch: try proposal.enactedEpoch.map { try $0.checked("Koios enacted_epoch") },
                droppedEpoch: try proposal.droppedEpoch.map { try $0.checked("Koios dropped_epoch") },
                expiredEpoch: try proposal.expiredEpoch.map { try $0.checked("Koios expired_epoch") }
            )
        } catch {
            throw CardanoChainError.koiosError("Failed to get proposal info: \(error)")
        }
    }

    /// Get the committee member information for a given committee member credential.
    /// - Parameter cold: The `CommitteeColdCredential` object representing the committee member.
    /// - Returns: The `CommitteeMemberInfo` object containing information about the committee member.
    public func committeeMemberInfo(cold: CommitteeColdCredential) async throws
        -> CommitteeMemberInfo
    {
        do {
            let response = try await api.client.committeeInfo()
            let committeeInfo = try response.ok.body.json

            let coldCredentialHex = cold.credential.payload.toHex.lowercased()
            let coldCredentialIsScript: Bool
            switch cold.credential {
            case .scriptHash:
                coldCredentialIsScript = true
            case .verificationKeyHash:
                coldCredentialIsScript = false
            }

            guard
                let member = committeeInfo.members?.first(where: {
                    $0.ccColdHex?.lowercased() == coldCredentialHex
                        && ($0.ccColdHasScript ?? false) == coldCredentialIsScript
                })
            else {
                throw CardanoChainError.valueError(
                    "Committee member not found for credential: \(cold)"
                )
            }

            guard let expirationEpoch: Int = try member.expirationEpoch.map({ try $0.checked("Koios committee expiration_epoch") }) else {
                throw CardanoChainError.valueError(
                    "Missing expiration epoch for committee member: \(cold)"
                )
            }

            // A member that never authorized a hot credential, or resigned, has none.
            let hotCredential: CommitteeHotCredential?
            if let hotHex = member.ccHotHex, let hotHasScript = member.ccHotHasScript {
                hotCredential = CommitteeHotCredential(
                    credential: hotHasScript
                        ? .scriptHash(try LedgerValues.hash(
                            hex: hotHex, as: ScriptHash.self, "Koios ScriptHash"))
                        : .verificationKeyHash(try LedgerValues.hash(
                            hex: hotHex, as: VerificationKeyHash.self, "Koios VerificationKeyHash"))
                )
            } else {
                hotCredential = nil
            }

            let currentEpoch = try await epoch()
            let status: CommitteeMemberStatus
            switch member.status {
                case .authorized:
                    status = expirationEpoch >= currentEpoch ? .active : .expired
                case .notAuthorized, .resigned:
                    status = .expired
                case nil:
                    status = expirationEpoch >= currentEpoch ? .unrecognized : .expired
            }

            return CommitteeMemberInfo(
                coldCredential: cold,
                hotCredential: hotCredential,
                expiration: try expirationEpoch.checked("Koios committee expiration_epoch"),
                status: status,
                isResigned: member.status.map { $0 == .resigned }
            )
        } catch let error as CardanoChainError {
            throw error
        } catch {
            throw CardanoChainError.koiosError("Failed to get committee member info: \(error)")
        }
    }

    /// Get the committee member information identified by an authorized hot credential.
    /// - Parameter hot: The `CommitteeHotCredential` the member has authorized.
    /// - Returns: The `CommitteeMemberInfo` object containing information about the committee member.
    public func committeeMemberInfo(hot: CommitteeHotCredential) async throws
        -> CommitteeMemberInfo
    {
        do {
            let response = try await api.client.committeeInfo()
            let committeeInfo = try response.ok.body.json

            let hotHexLower = hot.credential.payload.toHex.lowercased()
            let hotIsScript: Bool
            switch hot.credential {
            case .scriptHash:
                hotIsScript = true
            case .verificationKeyHash:
                hotIsScript = false
            }

            guard
                let member = committeeInfo.members?.first(where: {
                    $0.ccHotHex?.lowercased() == hotHexLower
                        && ($0.ccHotHasScript ?? false) == hotIsScript
                })
            else {
                throw CardanoChainError.valueError(
                    "Committee member not found for hot credential: \(hot)"
                )
            }

            guard let coldHex = member.ccColdHex else {
                throw CardanoChainError.valueError(
                    "Committee entry is missing cold credential hex for hot: \(hot)"
                )
            }
            let coldIsScript = member.ccColdHasScript ?? false
            let coldCredential: CommitteeColdCredential
            if coldIsScript {
                coldCredential = CommitteeColdCredential(
                    credential: .scriptHash(try LedgerValues.hash(hex: coldHex, as: ScriptHash.self, "Koios ScriptHash"))
                )
            } else {
                coldCredential = CommitteeColdCredential(
                    credential: .verificationKeyHash(
                        try LedgerValues.hash(hex: coldHex, as: VerificationKeyHash.self, "Koios VerificationKeyHash")
                    )
                )
            }

            guard let expirationEpoch: Int = try member.expirationEpoch.map({ try $0.checked("Koios committee expiration_epoch") }) else {
                throw CardanoChainError.valueError(
                    "Missing expiration epoch for committee member: \(coldCredential)"
                )
            }

            let currentEpoch = try await epoch()
            let status: CommitteeMemberStatus
            switch member.status {
                case .authorized:
                    status = expirationEpoch >= currentEpoch ? .active : .expired
                case .notAuthorized, .resigned:
                    status = .expired
                case nil:
                    status = expirationEpoch >= currentEpoch ? .unrecognized : .expired
            }

            return CommitteeMemberInfo(
                coldCredential: coldCredential,
                hotCredential: hot,
                expiration: try expirationEpoch.checked("Koios committee expiration_epoch"),
                status: status,
                isResigned: member.status.map { $0 == .resigned }
            )
        } catch let error as CardanoChainError {
            throw error
        } catch {
            throw CardanoChainError.koiosError(
                "Failed to get committee member info by hot credential: \(error)")
        }
    }

    // MARK: - Votes / Governance State

    public func govActionVotes(govActionID: GovActionID) async throws -> GovActionVotes {
        let proposalIdBech32 = try govActionID.id()
        let proposals = try await allProposals()

        let txHashLower = govActionID.transactionID.payload.toHex.lowercased()
        let idx = Int(govActionID.govActionIndex)

        guard let proposal = proposals.first(where: { p in
            if p.proposalId == proposalIdBech32 { return true }
            let pTx = p.proposalTxHash?.lowercased()
            let pIdx = p.proposalIndex.flatMap { Int(exactly: $0) }
            return pTx == txHashLower && pIdx == idx
        }) else {
            throw CardanoChainError.valueError("Governance action not found: \(govActionID)")
        }

        return try await buildKoiosGovActionVotes(
            govActionID: govActionID,
            proposal: proposal,
            proposalIdBech32: proposalIdBech32
        )
    }

    /// Every governance action Koios has, newest first as it lists them. A `select` must
    /// include `block_time`, `proposal_tx_hash` and `proposal_index`, which order the rows.
    private func allProposals(select: [String]? = nil) async throws -> [Components.Schemas.ProposalListPayload] {
        try await allRows("Koios proposals", order: "block_time.desc,proposal_tx_hash,proposal_index") {
            try await api.client.proposalList(
                Operations.ProposalList.Input(query: .init(select: select))
            ).ok.body.json
        }
    }

    public func govActionsAll() async throws -> [GovActionVotes] {
        let proposals = try await allProposals()

        var results: [GovActionVotes] = []
        for proposal in proposals {
            let txHashRaw = try LedgerValues.required(
                proposal.proposalTxHash, "Koios proposal proposal_tx_hash")
            let govActionID = GovActionID(
                transactionID: try LedgerValues.hash(hex: txHashRaw, as: TransactionId.self, "Koios TransactionId"),
                govActionIndex: try LedgerValues.required(proposal.proposalIndex, "Koios proposal_index")
                    .checked("Koios proposal_index")
            )
            let proposalIdBech32 = try proposal.proposalId ?? govActionID.id()
            results.append(try await buildKoiosGovActionVotes(
                govActionID: govActionID,
                proposal: proposal,
                proposalIdBech32: proposalIdBech32
            ))
        }
        return results
    }

    /// Lists the open governance actions without their votes, in one
    /// `proposal_list` request that selects only the columns needed (not the
    /// descriptions or anchor JSON) and is filtered here.
    public func openGovActions() async throws -> [OpenGovAction] {
        let epoch = try LedgerValues.integer(try await self.epoch(), as: UInt64.self, "current epoch")
        do {
            return try await allProposals(select: [
                "block_time", "proposal_tx_hash", "proposal_index", "proposal_type", "deposit", "proposed_epoch",
                "ratified_epoch", "enacted_epoch", "dropped_epoch", "expired_epoch", "expiration",
                "meta_url", "meta_hash",
            ]).compactMap { proposal in
                let txHash = try LedgerValues.required(proposal.proposalTxHash, "Koios proposal proposal_tx_hash")
                let concluded = proposal.ratifiedEpoch != nil || proposal.enactedEpoch != nil
                    || proposal.droppedEpoch != nil || proposal.expiredEpoch != nil
                let expiresAfter: UInt64? = try proposal.expiration.map { try $0.checked("Koios proposal expiration") }
                guard !concluded, OpenGovAction.isOpen(expiresAfter: expiresAfter, in: epoch) else { return nil }
                let type: GovActionCode = switch proposal.proposalType {
                case .parameterChange?: .parameterChangeAction
                case .hardForkInitiation?: .hardForkInitiationAction
                case .treasuryWithdrawals?: .treasuryWithdrawalsAction
                case .noConfidence?: .noConfidence
                case .newCommittee?: .updateCommittee
                case .newConstitution?: .newConstitution
                default: .infoAction
                }
                let anchor = try LedgerValues.optionalAnchor(
                    url: proposal.metaUrl, hash: proposal.metaHash, "Koios proposal anchor")
                return OpenGovAction(
                    govActionId: GovActionID(
                        transactionID: try LedgerValues.hash(hex: txHash, as: TransactionId.self, "Koios TransactionId"),
                        govActionIndex: try LedgerValues.required(proposal.proposalIndex, "Koios proposal_index")
                            .checked("Koios proposal_index")
                    ),
                    type: type,
                    deposit: try GovernanceParsing.parseLovelace(proposal.deposit),
                    anchor: anchor,
                    proposedIn: try proposal.proposedEpoch.map { try $0.checked("Koios proposed_epoch") },
                    expiresAfter: expiresAfter
                )
            }
        } catch {
            throw CardanoChainError.koiosError("Failed to list open proposals: \(error)")
        }
    }

    /// Shared mapping logic: given an already-fetched Koios proposal row, fetch its votes
    /// and assemble a `GovActionVotes`. Reused by both `govActionVotes(govActionID:)` and
    /// `govActionsAll()` to avoid the N+1 of refetching `proposalList()` per action.
    private func buildKoiosGovActionVotes(
        govActionID: GovActionID,
        proposal: Components.Schemas.ProposalListPayload,
        proposalIdBech32: String
    ) async throws -> GovActionVotes {
        let govAction = try parseKoiosGovAction(proposal.proposalDescription)

        // deposit / returnAddress / anchor straight from the proposal row.
        let deposit: Coin = try LedgerValues.required(
            GovernanceParsing.parseLovelace(proposal.deposit), "Koios proposal deposit")
        let returnAddrData = try Address.fromBech32(
            LedgerValues.required(proposal.returnAddress, "Koios proposal return_address")).toBytes()
        let anchor = try LedgerValues.optionalAnchor(
            url: proposal.metaUrl, hash: proposal.metaHash, "Koios proposal anchor")

        // Vote list for this proposal.
        let voteRows = try await allRows("Koios votes on \(proposalIdBech32)", order: "block_time.desc,voter_id") {
            try await api.client.proposalVotes(
                .init(query: .init(_proposalId: proposalIdBech32))
            ).ok.body.json
        }

        var committeeVotes: [SwiftCardanoNetwork.CommitteeVote] = []
        var dRepVotes: [SwiftCardanoNetwork.DRepVote] = []
        var stakePoolVotes: [SwiftCardanoNetwork.StakePoolVote] = []

        for row in voteRows {
            // A vote row always names its voter and its vote.
            let role = try LedgerValues.required(row.voterRole, "Koios vote voter_role")
            let hotOrPoolHex = try LedgerValues.required(row.voterHex, "Koios vote voter_hex")
            let voteRaw = try LedgerValues.required(row.vote, "Koios vote").rawValue
            guard let vote = GovernanceParsing.parseVote(voteRaw) else {
                throw CardanoChainError.valueError("Koios vote \(voteRaw) is not a vote")
            }
            /// Whether a committee or DRep voter is a script; Koios always says.
            func isScript() throws -> Bool {
                try LedgerValues.required(row.voterHasScript, "Koios vote voter_has_script")
            }

            switch role {
            case .constitutionalCommittee:
                let cred: CommitteeHotCredential = try isScript()
                    ? CommitteeHotCredential(credential: .scriptHash(try LedgerValues.hash(hex: hotOrPoolHex, as: ScriptHash.self, "Koios ScriptHash")))
                    : CommitteeHotCredential(credential: .verificationKeyHash(try LedgerValues.hash(hex: hotOrPoolHex, as: VerificationKeyHash.self, "Koios VerificationKeyHash")))
                committeeVotes.append(.init(credential: cred, vote: vote))
            case .dRep:
                let cred: DRepCredential = try isScript()
                    ? DRepCredential(credential: .scriptHash(try LedgerValues.hash(hex: hotOrPoolHex, as: ScriptHash.self, "Koios ScriptHash")))
                    : DRepCredential(credential: .verificationKeyHash(try LedgerValues.hash(hex: hotOrPoolHex, as: VerificationKeyHash.self, "Koios VerificationKeyHash")))
                dRepVotes.append(.init(credential: cred, vote: vote))
            case .spo:
                let pool = try PoolOperator(
                    from: .string(LedgerValues.required(row.voterId, "Koios stake pool vote voter_id")))
                stakePoolVotes.append(.init(poolOperator: pool, vote: vote))
            }
        }

        return GovActionVotes(
            govActionId: govActionID,
            govAction: govAction,
            committeeVotes: committeeVotes,
            dRepVotes: dRepVotes,
            stakePoolVotes: stakePoolVotes,
            deposit: deposit,
            depositReturnAddr: returnAddrData,
            anchor: anchor,
            proposedIn: try proposal.proposedEpoch.map { try $0.checked("Koios proposed_epoch") },
            expiresAfter: try proposal.expiration.map { try $0.checked("Koios expiration") },
            ratifiedEpoch: try proposal.ratifiedEpoch.map { try $0.checked("Koios ratified_epoch") },
            enactedEpoch: try proposal.enactedEpoch.map { try $0.checked("Koios enacted_epoch") },
            droppedEpoch: try proposal.droppedEpoch.map { try $0.checked("Koios dropped_epoch") },
            expiredEpoch: try proposal.expiredEpoch.map { try $0.checked("Koios expired_epoch") }
        )
    }

    public func committeeState() async throws -> CommitteeStateInfo {
        let response = try await api.client.committeeInfo()
        let committeeInfo = try response.ok.body.json

        let currentEpoch = try await epoch()

        let members: [CommitteeStateInfo.Member] = try (committeeInfo.members ?? []).compactMap { m in
            guard let coldHex = m.ccColdHex else { return nil }
            let coldIsScript = m.ccColdHasScript ?? false

            let cold: CommitteeColdCredential = coldIsScript
                ? CommitteeColdCredential(credential: .scriptHash(try LedgerValues.hash(hex: coldHex, as: ScriptHash.self, "Koios ScriptHash")))
                : CommitteeColdCredential(credential: .verificationKeyHash(try LedgerValues.hash(hex: coldHex, as: VerificationKeyHash.self, "Koios VerificationKeyHash")))

            let hot: CommitteeHotCredential? = try {
                guard let hotHex = m.ccHotHex else { return nil }
                let isScript = m.ccHotHasScript ?? false
                return isScript
                    ? CommitteeHotCredential(credential: .scriptHash(try LedgerValues.hash(hex: hotHex, as: ScriptHash.self, "Koios ScriptHash")))
                    : CommitteeHotCredential(credential: .verificationKeyHash(try LedgerValues.hash(hex: hotHex, as: VerificationKeyHash.self, "Koios VerificationKeyHash")))
            }()

            let expirationEpoch: Int? = try m.expirationEpoch.map { try $0.checked("Koios committee expiration_epoch") }
            let status: CommitteeMemberStatus = {
                switch m.status {
                case .authorized:
                    return (expirationEpoch ?? -1) >= currentEpoch ? .active : .expired
                case .notAuthorized, .resigned:
                    return .expired
                case nil:
                    return (expirationEpoch ?? -1) >= currentEpoch ? .unrecognized : .expired
                }
            }()

            return CommitteeStateInfo.Member(
                coldCredential: cold,
                hotCredential: hot,
                expiration: expirationEpoch.map { EpochNumber($0) },
                status: status,
                isResigned: m.status.map { $0 == .resigned }
            )
        }

        // No quorum means no committee (a state of no confidence): nil. Half
        // a fraction, or one outside [0, 1], is malformed and throws.
        let threshold: UnitInterval?
        switch (committeeInfo.quorumNumerator, committeeInfo.quorumDenominator) {
        case (nil, nil):
            threshold = nil
        case let (numerator?, denominator?):
            let n: UInt64 = try numerator.checked("Koios quorum_numerator")
            let d: UInt64 = try denominator.checked("Koios quorum_denominator")
            threshold = try LedgerValues.unitInterval(text: "\(n)/\(d)", "Koios committee quorum")
        default:
            throw CardanoChainError.koiosError("Koios reports only half of the committee quorum fraction")
        }

        return CommitteeStateInfo(members: members, threshold: threshold)
    }

    // MARK: - GovAction parsing

    /// Parse a Koios `proposal_description` (exact ledger JSON) into a real
    /// `GovAction`. The shape matches cardano-cli's
    /// `proposalProcedure.govAction` (tag + contents) — Koios indexes the
    /// ledger-state output. A missing or malformed description throws.
    private func parseKoiosGovAction(_ description: SwiftKoios.LedgerJSON?) throws -> GovAction {
        try LedgerGovActionJSON.govAction(description.map(ChainJSON.init), "Koios proposal_description") {
            try LedgerGovActionJSON.protocolParamUpdate($0, "Koios proposal_description")
        }
    }
}

// MARK: - Transactions by hash

extension KoiosChainContext {
    /// The bytes of a transaction on chain, from `tx_cbor`.
    public func transactionCBOR(hash: TransactionId) async throws -> Data {
        try await NoAnswer.unwrapped { try await readTransactionCBOR(hash: hash) }
    }

    /// ``transactionCBOR(hash:)`` that throws ``NoAnswer`` for a request refused.
    private func readTransactionCBOR(hash: TransactionId) async throws -> Data {
        let response = try await api.client.txCbor(
            Operations.TxCbor.Input(
                body: .json(.init(_txHashes: [hash.payload.toHex]))
            )
        )
        let results: [Components.Schemas.TxCborPayload]
        switch response {
        case .ok(let ok): results = try ok.body.json
        case .notFound: throw CardanoChainError.koiosError("Transaction \(hash) not found: \(response)")
        default:
            throw NoAnswer(error: .koiosError("Failed to get transaction \(hash): \(response)"))
        }
        guard let cbor = results.first?.cbor else {
            throw CardanoChainError.koiosError("Transaction \(hash) not found")
        }
        return try LedgerValues.hexBytes(cbor, "Koios transaction \(hash) CBOR")
    }
}
