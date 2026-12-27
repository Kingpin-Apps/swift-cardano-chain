#if NODESOCKET
import Foundation
import SwiftCardanoCore
import SwiftCardanoNetwork
#if CLIBACKENDS
import SwiftCardanoUtils
#endif
import SystemPackage

/// A chain context implementation that talks to a local `cardano-node` over its
/// Unix domain socket using the Node-to-Client (NtC) Ouroboros mini-protocols.
///
/// Backed by the [`swift-cardano-network`](https://github.com/Kingpin-Apps/swift-cardano-network)
/// library. The socket path and network can be supplied directly or pulled from
/// a `CardanoConfig`.
///
/// Each query method opens a fresh connection via `CardanoNode.withClient`, runs
/// the query, and closes the connection automatically — even if the query throws.
/// No explicit `close()` call is needed.
///
/// It is compiled only when the package's `NodeSocket` trait (or `CLIBackends`, which
/// enables it) is on, and only on macOS and Linux. The `CardanoConfig` initializer
/// needs `CLIBackends`.
///
/// ## Creating a Context
///
/// ```swift
/// // Direct: socket path + network preset (mainnet, preprod or preview)
/// let context = NodeSocketChainContext(
///     socketPath: FilePath("/ipc/node.socket"),
///     network: .mainnet
/// )
///
/// // From a CardanoConfig (CLIBackends trait only)
/// let context = try NodeSocketChainContext(cardanoConfig: cardanoConfig)
///
/// // Custom CardanoNetworkConfiguration (override timeouts, NtC versions, etc.)
/// var networkConfig = CardanoNetworkConfiguration.preview
/// networkConfig.connection.connectTimeoutSeconds = 30
/// networkConfig.connection.socketPath = "/ipc/node.socket"
/// let context = try NodeSocketChainContext(
///     networkConfig: networkConfig,
///     network: .preview
/// )
/// ```
public actor NodeSocketChainContext: ChainContext {

    // MARK: - Identity

    nonisolated public var name: String { "NodeSocket" }
    nonisolated public var type: ContextType { .online }

    // MARK: - State

    private let _networkConfig: CardanoNetworkConfiguration
    private let _network: Network
    private var _genesisParameters: GenesisParameters?
    private var _genesisParametersFetch: Task<GenesisParameters, Error>?
    /// Reads the genesis parameters in place of the node: the seam tests use
    /// to drive ``slotTimeline()`` without a socket. `nil` reads them from the node.
    private var genesisLoader: (@Sendable () async throws -> GenesisParameters)? = nil
    private var _protocolParameters: ProtocolParameters?
    private var _protocolParametersEpoch: Int?
    private var _protocolParametersFetch: Task<ProtocolParameters, Error>?
    private var _epoch: Int?
    private var lastEpochFetch: TimeInterval = 0
    private var _epochFetch: Task<Int, Error>?
    private let epochCacheTTL: TimeInterval = ChainStateCache.lifetime

    nonisolated public var networkId: NetworkId { _network.networkId }

    // MARK: - Async Properties

    /// The era of the protocol version in the current protocol parameters,
    /// which, unlike an epoch number, means the same on every network.
    public func era() async throws -> Era? {
        Self.era(of: try await protocolParameters())
    }

    /// The era `parameters`' protocol version belongs to.
    static func era(of parameters: ProtocolParameters) -> Era {
        LedgerValues.era(protocolMajor: parameters.protocolVersion.major)
    }

    public func epoch() async throws -> Int {
        if let cached = _epoch,
           (Date().timeIntervalSince1970 - lastEpochFetch) <= epochCacheTTL {
            return cached
        }
        if let inFlight = _epochFetch { return try await inFlight.value }

        // Cache writes happen inside the Task body so the result lands in the
        // cache even if the launching caller is cancelled mid-flight.
        let task = Task<Int, Error> {
            do {
                let value = try await self.fetchEpochFromNode()
                self._epoch = value
                self.lastEpochFetch = Date().timeIntervalSince1970
                self._epochFetch = nil
                return value
            } catch {
                self._epochFetch = nil
                throw error
            }
        }
        _epochFetch = task
        return try await task.value
    }

    private func fetchEpochFromNode() async throws -> Int {
        let response = try await withClient { try await $0.queryEpochNo() }
        return try response.checked("node epoch")
    }

    public func lastBlockSlot() async throws -> Int {
        let tip = try await withClient { try await $0.queryLedgerTip() }
        return try Self.slot(from: tip)
    }

    public func genesisParameters() async throws -> GenesisParameters {
        if let cached = _genesisParameters { return cached }
        if let inFlight = _genesisParametersFetch { return try await inFlight.value }

        let task = Task<GenesisParameters, Error> {
            do {
                let value = try await self.fetchGenesisFromNode()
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

    private func fetchGenesisFromNode() async throws -> GenesisParameters {
        if let genesisLoader { return try await genesisLoader() }
        let config = try await withClient { try await $0.queryGenesisConfig() }
        guard case .shelley(let shelley) = config else {
            throw CardanoChainError.operationError(
                "Unexpected genesis configuration era; expected Shelley")
        }
        return try Self.convertShelleyGenesis(shelley, network: _network)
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
                let value = try await self.fetchProtocolParametersFromNode()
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

    private func fetchProtocolParametersFromNode() async throws -> ProtocolParameters {
        try await withClient { try await $0.queryProtocolParameters() }
    }

    // MARK: - Initialization

    /// Direct initializer using an already-built `CardanoNetworkConfiguration`.
    ///
    /// - Parameters:
    ///   - networkConfig: The network configuration (must include `connection.socketPath`).
    ///   - network: The Cardano `Network` this context represents.
    /// - Throws: `CardanoChainError.valueError` if `socketPath` is missing.
    public init(
        networkConfig: CardanoNetworkConfiguration,
        network: Network = .mainnet
    ) throws {
        guard networkConfig.connection.socketPath != nil else {
            throw CardanoChainError.valueError(
                "CardanoNetworkConfiguration.connection.socketPath is required for NodeSocketChainContext"
            )
        }
        self._network = network
        self._networkConfig = networkConfig
    }

    /// Convenience initializer that builds a `CardanoNetworkConfiguration` from a socket
    /// path and a network preset.
    ///
    /// Presets exist for `.mainnet`, `.preprod` and `.preview`. Any other network gets a
    /// default configuration whose handshake uses mainnet's network magic, so for a devnet
    /// or SanchoNet build a `CardanoNetworkConfiguration` with `connection.networkMagic`
    /// set and use ``init(networkConfig:network:)`` instead.
    public init(
        socketPath: FilePath,
        network: Network = .mainnet
    ) {
        var config = Self.networkConfigPreset(for: network)
        config.connection.socketPath = socketPath.string
        self._network = network
        self._networkConfig = config
    }

    /// A context whose genesis parameters come from `genesisLoader` instead
    /// of the node. For tests.
    init(
        socketPath: FilePath,
        network: Network = .mainnet,
        genesisLoader: @escaping @Sendable () async throws -> GenesisParameters
    ) {
        var config = Self.networkConfigPreset(for: network)
        config.connection.socketPath = socketPath.string
        self._network = network
        self._networkConfig = config
        self.genesisLoader = genesisLoader
    }

#if CLIBACKENDS
    /// Builds a `NodeSocketChainContext` from a `CardanoConfig`, pulling the socket path
    /// and network off it.
    ///
    /// - Parameters:
    ///   - cardanoConfig: The Cardano configuration; `socket` must be non-nil.
    ///   - networkConfig: Optional base `CardanoNetworkConfiguration` to honor (e.g. with
    ///     custom `connectTimeoutSeconds`, `protocol.ntcVersions`, etc.). The
    ///     `socketPath` from `cardanoConfig` always wins; everything else is preserved.
    /// - Throws: `CardanoChainError.valueError` if `cardanoConfig.socket` is nil.
    public init(
        cardanoConfig: CardanoConfig,
        networkConfig: CardanoNetworkConfiguration? = nil
    ) throws {
        guard let socket = cardanoConfig.socket else {
            throw CardanoChainError.valueError(
                "CardanoConfig.socket is required for NodeSocketChainContext")
        }

        let merged = Self.makeNetworkConfig(
            socketPath: socket.string,
            network: cardanoConfig.network,
            base: networkConfig
        )

        self._network = cardanoConfig.network
        self._networkConfig = merged
    }
#endif

    // MARK: - ChainContext: Chain tip

    /// Fetch the current network tip — including block height — via the ChainSync
    /// mini-protocol.
    ///
    /// Local-state-query does not expose the block number, but every ChainSync
    /// `RollForward` / `RollBackward` message carries a `Tip` that does. This method
    /// opens a fresh connection, starts a `follow` stream from `origin`, takes the
    /// `Tip` off the first event, and tears the stream down — so the caller pays the
    /// cost of receiving exactly one (small) Byron block per call.
    ///
    /// - Returns: A `Tip` with the current network `point` (slot + hash) and `blockNo`.
    /// - Throws: `CardanoChainError.operationError` if the chain-sync stream finishes
    ///   without yielding an event.
    public func currentTip() async throws -> Tip {
        try await withClient { try await Self.fetchTip(via: $0) }
    }

    /// Query the current chain tip and enrich it with derived epoch / sync data.
    ///
    /// Combines three NtC queries plus a ChainSync round-trip on a single connection:
    /// - `LocalStateQuery.queryEpochNo` for the current epoch number,
    /// - `LocalStateQuery.queryGenesisConfig` for `systemStart`, `epochLength`, and
    ///   `slotLength`,
    /// - `ChainSync.follow` (one event) for the network `Tip`, which provides the
    ///   block height that LSQ does not expose.
    ///
    /// `slotInEpoch` and `slotsToEpochEnd` are derived from the slot using the
    /// network's Byron→Shelley transition epoch (mainnet=208, preprod=4, others=0).
    /// `syncProgress` is the wall-clock time of the tip slot divided by the wall-clock
    /// time elapsed since `systemStart`, expressed as a percentage with two decimals.
    public func chainTip() async throws -> ChainTip {
        let network = self._network
        let (tip, epochNo, era, epochLength, slotLength, systemStart) = try await withClient {
            connection in
            // LocalStateQuery uses a single state machine per connection — Acquire→Query→
            // Release — so the LSQ calls must be sequential. Run them first, finish their
            // sessions, then do the ChainSync round-trip last so its cancellation doesn't
            // overlap with anything else on the wire.
            let resolvedEpoch = try await connection.queryEpochNo()
            let resolvedEra = Self.era(of: try await connection.queryProtocolParameters()).rawValue
            let genConfig = try await connection.queryGenesisConfig()
            guard case .shelley(let shelley) = genConfig else {
                throw CardanoChainError.operationError(
                    "Unexpected genesis configuration era; expected Shelley")
            }
            let params = try Self.convertShelleyGenesis(shelley, network: network)
            let resolvedTip = try await Self.fetchTip(via: connection)
            return (
                resolvedTip,
                resolvedEpoch,
                resolvedEra,
                params.epochLength,
                params.slotLength,
                params.systemStart
            )
        }

        let slotInt: Int
        let hashHex: String?
        switch tip.point {
        case .origin:
            slotInt = 0
            hashHex = nil
        case .blockPoint(let slot, let hash):
            slotInt = try slot.checked("node tip slot")
            hashHex = hash.map { String(format: "%02x", $0) }.joined()
        }

        let (slotInEpoch, slotsToEpochEnd) = Self.epochSlotPosition(
            absoluteSlot: slotInt,
            network: network,
            shelleyEpochLength: epochLength.flatMap { Int(exactly: $0) }
        )

        let syncProgress = Self.syncProgressString(
            absoluteSlot: slotInt,
            network: network,
            systemStart: systemStart,
            shelleySlotLengthSeconds: slotLength
        )

        return ChainTip(
            block: BlockNumber(exactly: tip.blockNo),
            epoch: epochNo,
            era: era,
            hash: hashHex,
            slot: try slotInt.checked("node tip slot"),
            slotInEpoch: slotInEpoch.map { SlotNumber($0) },
            slotsToEpochEnd: slotsToEpochEnd.map { SlotNumber($0) },
            syncProgress: syncProgress
        )
    }

    // MARK: - ChainContext: UTxOs

    public func utxos(address: Address) async throws -> [UTxO] {
        try await withClient { try await $0.queryUTxO(for: [address]) }
    }

    public func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        let results = try await withClient { try await $0.queryUTxO(for: [input]) }
        guard let utxo = Self.utxo(results, matching: input) else { return nil }
        return (utxo, false)
    }

    /// The output among `results` whose reference is `input`, or `nil`: a
    /// node reply never answers for an input other than the one asked for.
    static func utxo(_ results: [UTxO], matching input: TransactionInput) -> UTxO? {
        results.first(where: { $0.input == input })
    }

    // MARK: - ChainContext: Submission and evaluation

    public func submitTxCBOR(cbor: Data) async throws -> String {
        let tx: Transaction
        do {
            tx = try Transaction.fromCBOR(data: cbor)
        } catch {
            throw CardanoChainError.invalidArgument(
                "Failed to decode transaction CBOR: \(error)")
        }

        do {
            let txId = try await withClient { try await $0.submitChecked(tx) }
            return txId.payload.toHex
        } catch {
            throw CardanoChainError.transactionFailed(
                "Failed to submit transaction: \(error)")
        }
    }

    /// Evaluate execution units of a transaction by running every Plutus script
    /// through the local CEK machine (via `swift-cardano-uplc`).
    ///
    /// All inputs are resolved and protocol parameters are fetched in a single
    /// connection scope, then the connection is closed before local evaluation
    /// begins.
    public func evaluateTxCBOR(cbor: Data) async throws -> [String: ExecutionUnits] {
        let tx: Transaction
        do {
            tx = try Transaction.fromCBOR(data: cbor)
        } catch {
            throw CardanoChainError.invalidArgument(
                "Failed to decode transaction CBOR: \(error)")
        }

        let regularInputs = tx.transactionBody.inputs.asArray
        let referenceInputs = tx.transactionBody.referenceInputs?.asList ?? []
        let allInputs = regularInputs + referenceInputs

        // Resolve all inputs and fetch protocol params in one connection.
        let (resolved, pp) = try await withClient { connection in
            var utxos: [UTxO] = []
            for input in allInputs {
                let results = try await connection.queryUTxO(for: [input])
                guard let utxo = Self.utxo(results, matching: input) else {
                    throw CardanoChainError.valueError(
                        "Cannot evaluate transaction: input \(input) not found in live UTxO set"
                    )
                }
                utxos.append(utxo)
            }
            let pp = try await connection.queryProtocolParameters()
            return (utxos, pp)
        }

        // A validity interval needs the chain's slot timeline; without one the
        // script cannot be given its time range and evaluation refuses it. The
        // timeline comes from the genesis parameters, and failing to read them is
        // an error — never a reason to evaluate without one.
        let timeline = try await self.slotTimeline()

        return try await evaluateTx(
            tx: tx,
            resolvedInputs: resolved,
            protocolParameters: pp,
            slotTimeline: timeline
        )
    }

    // MARK: - ChainContext: Stake addresses

    public func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        guard let stakePart = address.stakingPart else {
            throw CardanoChainError.invalidArgument(
                "Address does not have a staking part")
        }

        let credential: StakeCredential
        switch stakePart {
        case .verificationKeyHash(let hash):
            credential = StakeCredential(credential: .verificationKeyHash(hash))
        case .scriptHash(let hash):
            credential = StakeCredential(credential: .scriptHash(hash))
        case .pointerAddress:
            throw CardanoChainError.invalidArgument(
                "Pointer addresses are not supported for stake info queries")
        }

        let response = try await withClient {
            try await $0.queryFilteredDelegationsAndRewardAccounts([credential])
        }

        let credPayload = stakePart.hash()
        let bech32 = (try? address.toBech32()) ?? address.description

        let rewards = response.rewardAccounts.first { $0.credential.credential.payload == credPayload }
        let delegation = response.delegations.first { $0.credential.credential.payload == credPayload }

        guard let rewards else { return [] }

        // The query above leaves out the vote delegation. A node too old for
        // the one that has it, or a failure of it, makes it unknown and not
        // absent.
        let voteDelegations = try? await withClient {
            try await $0.queryFilteredVoteDelegatees([credential])
        }

        return [
            StakeAddressInfo(
                active: true,
                address: bech32,
                rewardAccountBalance: try rewards.lovelace.checked("node reward balance"),
                stakeDelegation: delegation?.poolOperator,
                voteDelegation: voteDelegations.flatMap {
                    Self.voteDelegation(of: credential, in: $0)
                },
                isVoteDelegationKnown: voteDelegations != nil
            )
        ]
    }

    /// The DRep `credential` delegates its vote to, matched by kind and hash.
    static func voteDelegation(of credential: StakeCredential, in delegatees: VoteDelegatees) -> DRep? {
        delegatees.entries.first { $0.credential == credential }?.drep
    }

    // MARK: - ChainContext: Stake pools

    public func stakePools() async throws -> [PoolOperator] {
        let response = try await withClient { try await $0.queryStakePools() }
        return response.poolOperators
    }

    // MARK: - ChainContext: Treasury

    public func treasury() async throws -> Coin {
        let response = try await withClient { try await $0.queryAccountState() }
        return Coin(response.treasury)
    }

    // MARK: - ChainContext: KES period info

    /// Returns KES period information for a stake pool by querying the consensus
    /// protocol state via the Node-to-Client `DebugChainDepState` query.
    ///
    /// The on-chain operational certificate counter is read from the node's
    /// `ChainDepState.operationalCertCounters` map (keyed by `PoolOperator`).
    /// On-disk values (`onDiskOpCertCount`, `onDiskKESStart`) are extracted from the
    /// supplied `opCert` when provided, mirroring the Ogmios backend behaviour.
    public func kesPeriodInfo(
        pool: PoolOperator?,
        opCert: OperationalCertificate?
    ) async throws -> KESPeriodInfo {
        guard let pool else {
            throw CardanoChainError.invalidArgument("Pool operator must be provided")
        }

        let chainDepState = try await withClient { try await $0.queryProtocolState() }
        let (onChainOpCertCount, nextChainOpCertCount) = try Self.opCertCounts(
            onChain: chainDepState.operationalCertCounters[pool])

        if let opCert {
            return KESPeriodInfo(
                onChainOpCertCount: onChainOpCertCount,
                onDiskOpCertCount: try opCert.sequenceNumber.checked("operational certificate sequence number"),
                nextChainOpCertCount: nextChainOpCertCount,
                onDiskKESStart: try opCert.kesPeriod.checked("operational certificate KES period")
            )
        }

        return KESPeriodInfo(
            onChainOpCertCount: onChainOpCertCount,
            nextChainOpCertCount: nextChainOpCertCount
        )
    }

    /// The on-chain operational certificate counter and the one the next
    /// certificate must carry. A pool that has never minted a block has no
    /// entry in the counters map: -1, and 0 next.
    static func opCertCounts(onChain counter: UInt64?) throws -> (onChain: Int, next: Int) {
        guard let counter else { return (-1, 0) }
        let onChain: Int = try counter.checked("node operational certificate counter")
        return (onChain, try LedgerValues.nextOpCertCount(after: onChain, "node operational certificate counter"))
    }

    public func stakePoolInfo(poolId: String) async throws -> StakePoolInfo {
        let poolOperator: PoolOperator
        do {
            poolOperator = try PoolOperator(from: poolId)
        } catch {
            throw CardanoChainError.invalidArgument("Invalid pool ID '\(poolId)': \(error)")
        }

        return try await withClient { connection in
            let paramsResult = try await connection.queryStakePoolParams(for: [poolOperator])
            guard let entry = paramsResult.entries.first(where: { $0.poolOperator == poolOperator }) else {
                throw CardanoChainError.valueError("Pool not found: \(poolId)")
            }

            var liveStake: UInt? = nil
            var liveSize: Decimal? = nil
            var retiringEpoch: UInt64? = nil

            // Each enrichment is `nil` only when the node does not support its
            // query or does not list the pool; a reply that fails to decode, or
            // holds a value out of range, throws.
            if let stateEntry = try await Self.optionalQuery({
                try await connection.queryPoolState([poolOperator])
            })?.entries.first(where: { $0.poolOperator == poolOperator }) {
                retiringEpoch = stateEntry.retiring
            }

            if let distrEntry = try await Self.optionalQuery({
                try await connection.queryPoolDistr([poolOperator])
            })?.entries.first(where: { $0.poolOperator == poolOperator }) {
                liveStake = try distrEntry.absoluteStake.map { try $0.checked("node pool absolute stake") }
                if distrEntry.stakeDenominator != 0 {
                    liveSize = Decimal(distrEntry.stakeNumerator) / Decimal(distrEntry.stakeDenominator)
                }
            }

            let status: PoolStatus = try retiringEpoch.map {
                .retiring(epoch: try $0.checked("node pool retiring epoch"))
            } ?? .registered

            return StakePoolInfo(
                poolParams: entry.params,
                liveStake: liveStake,
                liveSize: liveSize,
                status: status
            )
        }
    }

    public func drepInfo(drep: DRep) async throws -> DRepInfo {
        // Sequential LSQ queries on one connection: the state, then the stake.
        let (state, distribution) = try await withClient { connection in
            (try await connection.queryDRepState([drep]), try await connection.queryDRepStakeDistr([drep]))
        }

        guard let entry = state.entries.first(where: {
            (try? $0.drep.toPrimitive()) == (try? drep.toPrimitive())
        }) else {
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

        let anchor: Anchor? = try entry.anchor.map { la in
            Anchor(
                anchorUrl: try LedgerValues.url(la.url, "node DRep anchor URL"),
                anchorDataHash: try LedgerValues.anchorDataHash(la.dataHash, "node DRep anchor data hash")
            )
        }

        return DRepInfo(
            active: true,
            drep: drep,
            anchor: anchor,
            deposit: Coin(entry.deposit),
            // The ledger's distribution lists only DReps with stake, so one
            // absent from it has none delegated.
            stake: distribution.entries.first(where: {
                (try? $0.drep.toPrimitive()) == (try? drep.toPrimitive())
            })?.stake ?? 0,
            expiry: entry.expiry,
            status: .registered
        )
    }

    public func govActionInfo(govActionID: GovActionID) async throws -> GovActionInfo {
        let proposals = try await withClient { try await $0.queryProposals([govActionID]) }

        guard let proposal = proposals.proposals.first(where: {
            $0.govActionId.transactionID == govActionID.transactionID
                && $0.govActionId.govActionIndex == govActionID.govActionIndex
        }) else {
            throw CardanoChainError.valueError("Governance action not found: \(govActionID)")
        }

        return GovActionInfo(
            govActionId: govActionID,
            govAction: proposal.proposalProcedure.govAction,
            proposedIn: proposal.proposedIn,
            expiresAfter: proposal.expiresAfter
        )
    }

    public func committeeMemberInfo(
        cold: CommitteeColdCredential
    ) async throws -> CommitteeMemberInfo {
        let filter = CommitteeMembersFilter(coldCredentials: [cold])
        let state = try await withClient { try await $0.queryCommitteeMembersState(filter) }

        guard let entry = state.members.first(where: {
            (try? $0.coldCredential.toPrimitive()) == (try? cold.toPrimitive())
        }) else {
            throw CardanoChainError.valueError(
                "Committee member not found for credential: \(cold)")
        }

        let hotCredential: CommitteeHotCredential?
        switch entry.state.hotCredentialStatus {
        case .authorised(let cred), .resigned(let cred):
            hotCredential = cred
        case .notAuthorised:
            hotCredential = nil
        }

        let status: CommitteeMemberStatus
        switch entry.state.memberStatus {
        case .active:        status = .active
        case .expired:       status = .expired
        case .unrecognised:  status = .unrecognized
        }

        return CommitteeMemberInfo(
            coldCredential: cold,
            hotCredential: hotCredential,
            expiration: entry.state.termExpiry.map { EpochNumber($0) },
            status: status,
            isResigned: Self.hasResigned(entry.state.hotCredentialStatus)
        )
    }

    public func committeeMemberInfo(
        hot: CommitteeHotCredential
    ) async throws -> CommitteeMemberInfo {
        let filter = CommitteeMembersFilter(hotCredentials: [hot])
        let state = try await withClient { try await $0.queryCommitteeMembersState(filter) }

        guard let entry = state.members.first else {
            throw CardanoChainError.valueError(
                "Committee member not found for hot credential: \(hot)")
        }

        let hotCredential: CommitteeHotCredential?
        switch entry.state.hotCredentialStatus {
        case .authorised(let cred), .resigned(let cred):
            hotCredential = cred
        case .notAuthorised:
            hotCredential = nil
        }

        let status: CommitteeMemberStatus
        switch entry.state.memberStatus {
        case .active:        status = .active
        case .expired:       status = .expired
        case .unrecognised:  status = .unrecognized
        }

        return CommitteeMemberInfo(
            coldCredential: entry.coldCredential,
            hotCredential: hotCredential,
            expiration: entry.state.termExpiry.map { EpochNumber($0) },
            status: status,
            isResigned: Self.hasResigned(entry.state.hotCredentialStatus)
        )
    }

    // MARK: - Votes / Governance State

    public func govActionVotes(govActionID: GovActionID) async throws -> GovActionVotes {
        let proposals = try await withClient { try await $0.queryProposals([govActionID]) }

        guard let proposal = proposals.proposals.first(where: {
            $0.govActionId.transactionID == govActionID.transactionID
                && $0.govActionId.govActionIndex == govActionID.govActionIndex
        }) else {
            throw CardanoChainError.valueError("Governance action not found: \(govActionID)")
        }

        return Self.mapProposal(proposal, currentEpoch: nil)
    }

    public func govActionsAll() async throws -> [GovActionVotes] {
        let govState = try await withClient { try await $0.queryGovernanceState() }
        return govState.proposals.proposals.map {
            Self.mapProposal($0, currentEpoch: nil)
        }
    }

    public func drepStakeDistribution() async throws -> [SwiftCardanoNetwork.DRepStakeEntry] {
        let distr = try await withClient { try await $0.queryDRepStakeDistr([]) }
        return distr.entries
    }

    public func spoStakeDistribution() async throws -> [SwiftCardanoNetwork.SPOStakeEntry] {
        let distr = try await withClient { try await $0.querySPOStakeDistr(nil) }
        return distr.entries
    }

    static func hasResigned(_ status: HotCredentialStatus) -> Bool {
        if case .resigned = status { true } else { false }
    }

    public func committeeState() async throws -> CommitteeStateInfo {
        let state = try await withClient { try await $0.queryCommitteeMembersState(.all) }

        let members: [CommitteeStateInfo.Member] = state.members.map { entry in
            let hot: CommitteeHotCredential?
            switch entry.state.hotCredentialStatus {
            case .authorised(let cred), .resigned(let cred):
                hot = cred
            case .notAuthorised:
                hot = nil
            }

            let status: CommitteeMemberStatus
            switch entry.state.memberStatus {
            case .active:        status = .active
            case .expired:       status = .expired
            case .unrecognised:  status = .unrecognized
            }

            return CommitteeStateInfo.Member(
                coldCredential: entry.coldCredential,
                hotCredential: hot,
                expiration: entry.state.termExpiry.map { EpochNumber($0) },
                status: status,
                isResigned: Self.hasResigned(entry.state.hotCredentialStatus)
            )
        }

        return CommitteeStateInfo(members: members, threshold: try Self.committeeThreshold(state.threshold))
    }

    /// The node's quorum fraction, exactly; `nil` when the ledger has no
    /// committee (a state of no confidence).
    ///
    /// - Throws: When the fraction is negative, above one or too large.
    static func committeeThreshold(_ fraction: Fraction?) throws -> UnitInterval? {
        try fraction.map {
            try LedgerValues.unitInterval(text: "\($0.numerator)/\($0.denominator)", "node committee quorum")
        }
    }

    private static func mapProposal(
        _ proposal: SwiftCardanoNetwork.GovernanceProposal,
        currentEpoch: UInt64?
    ) -> GovActionVotes {
        let pp = proposal.proposalProcedure
        let expiredEpoch: UInt64? = currentEpoch.map {
            $0 > proposal.expiresAfter ? $0 : nil
        } ?? nil

        return GovActionVotes(
            govActionId: proposal.govActionId,
            govAction: pp.govAction,
            committeeVotes: proposal.committeeVotes,
            dRepVotes: proposal.dRepVotes,
            stakePoolVotes: proposal.stakePoolVotes,
            deposit: pp.deposit,
            depositReturnAddr: pp.rewardAccount,
            anchor: pp.anchor,
            proposedIn: proposal.proposedIn,
            expiresAfter: proposal.expiresAfter,
            ratifiedEpoch: nil,
            enactedEpoch: nil,
            droppedEpoch: nil,
            expiredEpoch: expiredEpoch
        )
    }

    // MARK: - Internal helpers (exposed for testing via @testable import)

    /// Build a `CardanoNetworkConfiguration` for the given socket and network,
    /// honoring an optional caller-supplied base configuration. The `socketPath`
    /// always wins; any other tunables on `base` are preserved.
    static func makeNetworkConfig(
        socketPath: String,
        network: Network,
        base: CardanoNetworkConfiguration?
    ) -> CardanoNetworkConfiguration {
        var config = base ?? networkConfigPreset(for: network)
        config.connection.socketPath = socketPath
        return config
    }

    /// Pick the matching `CardanoNetworkConfiguration` preset for a `Network`.
    static func networkConfigPreset(for network: Network) -> CardanoNetworkConfiguration {
        switch network {
        case .mainnet: return .mainnet
        case .preview: return .preview
        case .preprod: return .preprod
        default: return CardanoNetworkConfiguration()
        }
    }

    /// Convert a `ShelleyGenesis` returned by the node into `GenesisParameters`.
    static func convertShelleyGenesis(
        _ genesis: ShelleyGenesis,
        network: Network
    ) throws -> GenesisParameters {
        // A start the node reports must parse; it is never replaced by the current time.
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let systemStartDate = plain.date(from: genesis.systemStart)
            ?? fractional.date(from: genesis.systemStart)
        else {
            throw CardanoChainError.valueError("Node genesis systemStart \(genesis.systemStart) is not an ISO 8601 date")
        }

        return GenesisParameters(
            activeSlotsCoefficient: genesis.activeSlotsCoeff,
            epochLength: genesis.epochLength,
            maxKesEvolutions: genesis.maxKESEvolutions,
            maxLovelaceSupply: genesis.maxLovelaceSupply,
            networkId: genesis.networkId,
            networkMagic: genesis.networkMagic,
            securityParam: genesis.securityParam,
            slotLength: genesis.slotLength,
            slotsPerKesPeriod: genesis.slotsPerKESPeriod,
            systemStart: systemStartDate,
            updateQuorum: genesis.updateQuorum
        )
    }

    /// Extract a slot number from a chain `Point`. Returns `0` for `.origin`.
    static func slot(from point: Point) throws -> Int {
        switch point {
        case .origin:
            return 0
        case .blockPoint(let slot, _):
            return try slot.checked("node slot")
        }
    }

    /// Take the first ChainSync event off `connection.follow(from: [])` and return
    /// the `Tip` it carries. The stream is cancelled on return so we receive exactly
    /// one Byron block per call.
    static func fetchTip(via connection: NodeToClientConnection) async throws -> Tip {
        for try await event in connection.follow(from: []) {
            switch event {
            case .rollForward(_, let tip):
                return tip
            case .rollBackward(_, let tip):
                return tip
            }
        }
        throw CardanoChainError.operationError(
            "ChainSync stream ended without yielding a tip")
    }

    /// Byron→Shelley transition epoch per network. After this many Byron-era epochs
    /// the chain switched to Shelley slot timings.
    static func byronTransitionEpoch(for network: Network) -> Int {
        switch network {
        case .mainnet: return 208
        case .preprod: return 4
        default:       return 0
        }
    }

    /// Byron-era constants (fixed across all networks).
    static let byronEpochLength: Int = 21600
    static let byronSlotLengthSeconds: Int = 20

    /// Compute (slotInEpoch, slotsToEpochEnd) for an absolute slot, accounting for
    /// the Byron→Shelley transition. Returns `(nil, nil)` when `shelleyEpochLength`
    /// is missing or non-positive.
    static func epochSlotPosition(
        absoluteSlot: Int,
        network: Network,
        shelleyEpochLength: Int?
    ) -> (Int?, Int?) {
        let byronTotalSlots = byronTransitionEpoch(for: network) * byronEpochLength
        if absoluteSlot < byronTotalSlots {
            let inEpoch = absoluteSlot % byronEpochLength
            return (inEpoch, byronEpochLength - inEpoch)
        }
        guard let epochLength = shelleyEpochLength, epochLength > 0 else {
            return (nil, nil)
        }
        let slotsSinceShelley = absoluteSlot - byronTotalSlots
        let inEpoch = slotsSinceShelley % epochLength
        return (inEpoch, epochLength - inEpoch)
    }

    /// Format `syncProgress` as a percentage string (e.g. `"99.87"`) by dividing the
    /// wall-clock time of the tip slot by the wall-clock time elapsed since
    /// `systemStart`. Returns `nil` if any required genesis field is missing.
    static func syncProgressString(
        absoluteSlot: Int,
        network: Network,
        systemStart: Date?,
        shelleySlotLengthSeconds: Decimal?
    ) -> String? {
        guard let systemStart,
              let shelleySlotLengthSeconds,
              shelleySlotLengthSeconds > 0
        else { return nil }
        // A percentage to two places, so a Double is precise enough here.
        let slotSeconds = NSDecimalNumber(decimal: shelleySlotLengthSeconds).doubleValue

        let byronTotalSlots = byronTransitionEpoch(for: network) * byronEpochLength
        let tipSecondsSinceStart: Double
        if absoluteSlot < byronTotalSlots {
            tipSecondsSinceStart = Double(absoluteSlot * byronSlotLengthSeconds)
        } else {
            let byronSeconds = Double(byronTotalSlots * byronSlotLengthSeconds)
            let shelleySeconds = Double(absoluteSlot - byronTotalSlots) * slotSeconds
            tipSecondsSinceStart = byronSeconds + shelleySeconds
        }

        let wallClockSeconds = Date().timeIntervalSince(systemStart)
        guard wallClockSeconds > 0 else { return "0.00" }
        let pct = max(0.0, min(100.0, (tipSecondsSinceStart / wallClockSeconds) * 100.0))
        return String(format: "%.2f", pct)
    }

    // MARK: - Private: scoped connection helper

    @discardableResult
    /// The result of a local-state query the node may not support, or `nil`
    /// when the negotiated node-to-client version does not offer it. Any other
    /// failure, including a reply that does not decode, throws.
    static func optionalQuery<T>(
        isolation: isolated (any Actor)? = #isolation, _ query: () async throws -> T
    ) async throws -> T? {
        do {
            return try await query()
        } catch LocalStateQueryError.queryNotSupported {
            return nil
        }
    }

    private func withClient<Result: Sendable>(
        _ body: @Sendable (NodeToClientConnection) async throws -> Result
    ) async throws -> Result {
        try await CardanoNode.withClient(config: _networkConfig, body: body)
    }
}

#endif
