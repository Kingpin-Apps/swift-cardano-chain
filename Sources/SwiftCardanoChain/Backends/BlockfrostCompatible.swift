import Foundation
import OpenAPIRuntime
import SwiftBlockfrostAPI
import SwiftCardanoCore
import SwiftCardanoNetwork

/// A chain context that serves its queries through a Blockfrost-compatible API.
///
/// Blockfrost.io is shutting down (preview 2026-12-15, preprod 2026-12-30, mainnet
/// 2027-01-31). Several providers serve the same `/api/v0` paths, so their contexts
/// reuse ``BlockFrostChainContext`` underneath. Every query is forwarded to
/// ``blockfrost``. A provider's own context replaces a query where the provider's
/// Blockfrost-compatible API falls short, for example ``NexusChainContext/stakeAddressInfo(address:)``.
public protocol BlockfrostCompatibleChainContext: ChainContext {
    /// The Blockfrost-compatible context that serves the queries.
    var blockfrost: BlockFrostChainContext { get }
}

public extension BlockfrostCompatibleChainContext {
    nonisolated var type: ContextType { .online }
    nonisolated var networkId: NetworkId { blockfrost.networkId }

    func protocolParameters() async throws -> ProtocolParameters { try await blockfrost.protocolParameters() }
    func genesisParameters() async throws -> GenesisParameters { try await blockfrost.genesisParameters() }
    func epoch() async throws -> Int { try await blockfrost.epoch() }
    func era() async throws -> Era? { try await blockfrost.era() }
    func lastBlockSlot() async throws -> Int { try await blockfrost.lastBlockSlot() }
    func chainTip() async throws -> ChainTip { try await blockfrost.chainTip() }
    func utxos(address: Address) async throws -> [UTxO] { try await blockfrost.utxos(address: address) }
    func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        try await blockfrost.utxo(input: input)
    }
    func transactionCBOR(hash: TransactionId) async throws -> Data {
        try await blockfrost.transactionCBOR(hash: hash)
    }
    func submitTxCBOR(cbor: Data) async throws -> String { try await blockfrost.submitTxCBOR(cbor: cbor) }
    func evaluateTxCBOR(cbor: Data) async throws -> [String: ExecutionUnits] {
        try await blockfrost.evaluateTxCBOR(cbor: cbor)
    }
    func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        try await blockfrost.stakeAddressInfo(address: address)
    }
    func stakePools() async throws -> [PoolOperator] { try await blockfrost.stakePools() }
    func kesPeriodInfo(pool: PoolOperator?, opCert: OperationalCertificate?) async throws -> KESPeriodInfo {
        try await blockfrost.kesPeriodInfo(pool: pool, opCert: opCert)
    }
    func stakePoolInfo(poolId: String) async throws -> StakePoolInfo {
        try await blockfrost.stakePoolInfo(poolId: poolId)
    }
    func stakePoolInfo(poolId: String, strict: Bool) async throws -> StakePoolInfo {
        try await blockfrost.stakePoolInfo(poolId: poolId, strict: strict)
    }
    func treasury() async throws -> Coin { try await blockfrost.treasury() }
    func drepInfo(drep: DRep) async throws -> DRepInfo { try await blockfrost.drepInfo(drep: drep) }
    func govActionInfo(govActionID: GovActionID) async throws -> GovActionInfo {
        try await blockfrost.govActionInfo(govActionID: govActionID)
    }
    func committeeMemberInfo(cold: CommitteeColdCredential) async throws -> CommitteeMemberInfo {
        try await blockfrost.committeeMemberInfo(cold: cold)
    }
    func committeeMemberInfo(hot: CommitteeHotCredential) async throws -> CommitteeMemberInfo {
        try await blockfrost.committeeMemberInfo(hot: hot)
    }
    func govActionVotes(govActionID: GovActionID) async throws -> GovActionVotes {
        try await blockfrost.govActionVotes(govActionID: govActionID)
    }
    func govActionsAll() async throws -> [GovActionVotes] { try await blockfrost.govActionsAll() }
    func openGovActions() async throws -> [OpenGovAction] { try await blockfrost.openGovActions() }
    func committeeState() async throws -> CommitteeStateInfo { try await blockfrost.committeeState() }
}

/// Resolves a provider API key from an argument or an environment variable.
func resolveProviderKey(
    _ apiKey: String?, environmentVariable: String?, provider: String
) throws -> String {
    if let apiKey, !apiKey.isEmpty { return apiKey }
    if let environmentVariable,
       let value = ProcessInfo.processInfo.environment[environmentVariable], !value.isEmpty {
        return value
    }
    throw CardanoChainError.invalidArgument(
        "\(provider) needs an API key: pass apiKey or set \(environmentVariable ?? "an environment variable")."
    )
}

// MARK: - Demeter

/// A chain context backed by Demeter's Blockfrost-compatible API (TxPipe, served by Dolos).
///
/// ```swift
/// let context = try await DemeterChainContext(apiKey: "dmtr_...", network: .preprod)
/// ```
///
/// Each Demeter key serves one network. Demeter does not serve the mempool,
/// `/metrics`, IPFS or webhooks. Its rate-limit (429) and auth (401) errors come back
/// with an empty body, and each evaluate call counts as 10 requests.
///
/// Demeter also hosts Ogmios, Kupo and UTxO RPC; use ``OgmiosChainContext``,
/// ``KupoChainContext`` or the UTxO RPC context with its `dmtr-api-key` header for those.
public actor DemeterChainContext: BlockfrostCompatibleChainContext {
    nonisolated public var name: String { "Demeter" }
    public let blockfrost: BlockFrostChainContext

    /// The Blockfrost-compatible base URL for `network`.
    public static func baseURL(for network: SwiftCardanoCore.Network) throws -> String {
        switch network {
        case .mainnet: return "https://cardano-mainnet.blockfrost-m1.dmtr.host/api/v0"
        case .preprod: return "https://cardano-preprod.blockfrost-m1.dmtr.host/api/v0"
        case .preview: return "https://cardano-preview.blockfrost-m1.dmtr.host/api/v0"
        default:
            throw CardanoChainError.unsupportedNetwork("Demeter does not serve \(network).")
        }
    }

    /// Creates a Demeter context.
    ///
    /// - Parameters:
    ///   - apiKey: The Demeter port key. If `nil`, it is read from `environmentVariable`.
    ///   - network: `.mainnet`, `.preprod` or `.preview`; it must match the key's network.
    ///   - environmentVariable: Defaults to `DEMETER_API_KEY`.
    ///   - client: A pre-built Blockfrost `Client`, for tests.
    public init(
        apiKey: String? = nil,
        network: SwiftCardanoCore.Network = .mainnet,
        environmentVariable: String? = "DEMETER_API_KEY",
        client: Client? = nil
    ) async throws {
        let key = try resolveProviderKey(apiKey, environmentVariable: environmentVariable, provider: "Demeter")
        self.blockfrost = try await BlockFrostChainContext(
            projectId: key,
            network: network,
            basePath: try Self.baseURL(for: network),
            environmentVariable: nil,
            client: client
        )
    }
}

// MARK: - Iagon Insight

/// A chain context backed by Iagon Insight's Blockfrost-compatible API.
///
/// ```swift
/// let context = try await IagonInsightChainContext(apiKey: "iagi_...", network: .mainnet)
/// ```
///
/// Iagon Insight serves mainnet and preprod only; there is no preview. One key works
/// on both networks. It does not serve IPFS, NutLink or `/metrics`. Iagon also serves a
/// Koios-compatible API at `/koios/v1` and its own `/v1` API.
public actor IagonInsightChainContext: BlockfrostCompatibleChainContext {
    nonisolated public var name: String { "Iagon Insight" }
    public let blockfrost: BlockFrostChainContext

    /// The Blockfrost-compatible base URL for `network`.
    public static func baseURL(for network: SwiftCardanoCore.Network) throws -> String {
        switch network {
        case .mainnet: return "https://mainnet.insight.iagon.com/api/v0"
        case .preprod: return "https://preprod.insight.iagon.com/api/v0"
        default:
            throw CardanoChainError.unsupportedNetwork(
                "Iagon Insight serves mainnet and preprod only, not \(network).")
        }
    }

    /// Creates an Iagon Insight context.
    ///
    /// - Parameters:
    ///   - apiKey: The Iagon Insight key (`iagi_…`). If `nil`, it is read from `environmentVariable`.
    ///   - network: `.mainnet` or `.preprod`.
    ///   - environmentVariable: Defaults to `IAGON_API_KEY`.
    ///   - client: A pre-built Blockfrost `Client`, for tests.
    public init(
        apiKey: String? = nil,
        network: SwiftCardanoCore.Network = .mainnet,
        environmentVariable: String? = "IAGON_API_KEY",
        client: Client? = nil
    ) async throws {
        let basePath = try Self.baseURL(for: network)
        let key = try resolveProviderKey(apiKey, environmentVariable: environmentVariable, provider: "Iagon Insight")
        self.blockfrost = try await BlockFrostChainContext(
            projectId: key,
            network: network,
            basePath: basePath,
            environmentVariable: nil,
            client: client
        )
    }
}

// MARK: - Nexus

/// A chain context backed by GeroWallet Nexus.
///
/// ```swift
/// let context = try await NexusChainContext(apiKey: "nxs_...", network: .mainnet)
/// ```
///
/// Most queries go through Nexus's Blockfrost-compatible API at
/// `https://nexus.gerowallet.io/api/v0`. Nexus does not serve the Blockfrost account
/// endpoint, so ``stakeAddressInfo(address:)`` uses Nexus's own
/// `/api/account/{stakeAddress}/info` instead.
///
/// Each Nexus key is tied to one chain and one network. Pool history is unavailable,
/// the mempool shows only transactions submitted through Nexus, and there are no webhooks.
public actor NexusChainContext: BlockfrostCompatibleChainContext {
    nonisolated public var name: String { "Nexus" }
    public let blockfrost: BlockFrostChainContext

    /// The function that sends Nexus native API requests.
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// The Blockfrost-compatible base URL, the same for every network.
    public static let blockfrostBaseURL = "https://nexus.gerowallet.io/api/v0"
    /// The base URL of Nexus's own API.
    public static let nativeBaseURL = URL(string: "https://nexus.gerowallet.io/api")!

    private let apiKey: String
    private let fetch: Fetch

    /// Creates a Nexus context.
    ///
    /// - Parameters:
    ///   - apiKey: The Nexus key (`nxs_…`). If `nil`, it is read from `environmentVariable`.
    ///   - network: `.mainnet`, `.preprod` or `.preview`; it must match the key's network.
    ///   - environmentVariable: Defaults to `NEXUS_API_KEY`.
    ///   - client: A pre-built Blockfrost `Client`, for tests.
    ///   - fetch: Sends native API requests; defaults to `URLSession.shared`.
    public init(
        apiKey: String? = nil,
        network: SwiftCardanoCore.Network = .mainnet,
        environmentVariable: String? = "NEXUS_API_KEY",
        client: Client? = nil,
        fetch: Fetch? = nil
    ) async throws {
        switch network {
        case .mainnet, .preprod, .preview: break
        default: throw CardanoChainError.unsupportedNetwork("Nexus does not serve \(network).")
        }
        let key = try resolveProviderKey(apiKey, environmentVariable: environmentVariable, provider: "Nexus")
        self.apiKey = key
        self.fetch = fetch ?? { try await URLSession.shared.data(for: $0) }
        self.blockfrost = try await BlockFrostChainContext(
            projectId: key,
            network: network,
            basePath: Self.blockfrostBaseURL,
            environmentVariable: nil,
            client: client
        )
    }

    private struct AccountInformation: Decodable {
        let active: Bool?
        let activeEpoch: Int?
        let stakeAddress: String?
        let withdrawableAmount: String?
        let poolId: String?
        let drepId: String?
    }

    /// Get the stake address information from Nexus's own account endpoint.
    public func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        let bech32 = try address.toBech32()
        var request = URLRequest(
            url: Self.nativeBaseURL.appendingPathComponent("account/\(bech32)/info"))
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await fetch(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw CardanoChainError.operationError(
                "Nexus account info for \(bech32) returned HTTP \(status): \(String(decoding: data, as: UTF8.self))")
        }
        let info: AccountInformation
        do {
            info = try JSONDecoder().decode(AccountInformation.self, from: data)
        } catch {
            throw CardanoChainError.valueError("Unreadable Nexus account info: \(error)")
        }
        return [
            StakeAddressInfo(
                active: info.active ?? (info.poolId != nil),
                activeEpoch: try info.activeEpoch.map { try $0.checked("Nexus activeEpoch") },
                address: info.stakeAddress ?? bech32,
                rewardAccountBalance: try LedgerValues.integer(
                    text: info.withdrawableAmount ?? "0", "Nexus withdrawableAmount"),
                stakeDelegation: try info.poolId.map { try PoolOperator(from: $0) },
                voteDelegation: try info.drepId.map { try DRep(from: $0) }
            )
        ]
    }
}
