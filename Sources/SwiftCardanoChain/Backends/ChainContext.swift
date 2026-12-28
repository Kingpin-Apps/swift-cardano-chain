import Foundation
import SwiftCardanoCore
import SwiftCardanoNetwork
import SwiftCardanoUPLC

/// Enum representing transaction data input types.
public enum TransactionData: Sendable {
    case transaction(Transaction)
    case bytes(Data)
    case string(String)
}

/// Enum representing the type of chain context, either online or offline.
public enum ContextType: Sendable {
    case online
    case offline
}

/// Interfaces through which the library interacts with the Cardano blockchain.
public protocol ChainContext: Sendable, CustomStringConvertible, CustomDebugStringConvertible {

    /// The name of the chain context
    var name: String { get }

    /// The type of the chain context
    var type: ContextType { get }

    /// Get current network id
    var networkId: NetworkId { get }

    /// Get current protocol parameters.
    func protocolParameters() async throws -> ProtocolParameters

    /// Get chain genesis parameters.
    func genesisParameters() async throws -> GenesisParameters

    /// How to turn this chain's slots into POSIX time, which a Plutus script
    /// needs to see a validity interval, or `nil` when the chain does not say
    /// enough to be sure.
    ///
    /// Read from the genesis parameters by default. A context for a chain whose
    /// genesis does not settle it, such as a private network that never had a
    /// Byron era, can give its own.
    func slotTimeline() async throws -> SlotTimeline?

    /// Current epoch number.
    func epoch() async throws -> Int

    /// Current era.
    func era() async throws -> Era?

    /// Slot number of last block.
    func lastBlockSlot() async throws -> Int
    
    /// Get the current chain tip information, including the slot number, block hash, and block number.
    /// - Returns: A `ChainTip` object containing the current chain tip information.
    func chainTip() async throws -> ChainTip

    /// Get all UTxOs associated with an address.
    ///
    /// - Parameter address: An address, potentially bech32 encoded.
    /// - Returns: A list of UTxOs.
    /// - Throws: ``IncompleteListError``, which carries every other output, when the reference
    ///   script of one cannot be read. No output is left out or returned without its script.
    func utxos(address: Address) async throws -> [UTxO]

    /// Get the UTxO for a specific transaction input.
    ///
    /// - Parameter input: A transaction input identifying the UTxO by transaction hash and output index.
    /// - Returns: A tuple of the UTxO and a boolean indicating whether it has been spent,
    ///   or `nil` if the UTxO does not exist or cannot be found.
    ///   Note: backends that only query the live UTxO set (CardanoCLI, NodeSocket, Ogmios,
    ///   and UTxO RPC without a wrapped context) always return `isSpent: false` when a
    ///   result is returned, and `nil` for spent UTxOs.
    func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)?

    /// The bytes of a transaction already on chain, exactly as it was
    /// submitted.
    ///
    /// Backends that only see the live ledger state — a node, Ogmios, Yaci
    /// Store — cannot look transactions up and throw
    /// `CardanoChainError.notImplemented`.
    ///
    /// - Parameter hash: The transaction id.
    /// - Returns: The transaction's CBOR.
    func transactionCBOR(hash: TransactionId) async throws -> Data

    /// Submit a serialized transaction to the blockchain.
    ///
    /// - Parameter cbor: The serialized transaction to be submitted.
    /// - Returns: The transaction id as a hex string.
    /// - Throws: An error, usually a ``CardanoChainError``, when the transaction cannot be
    ///   decoded or the backend rejects it; which case depends on the backend.
    func submitTxCBOR(cbor: Data) async throws -> String

    /// Evaluate execution units of a transaction.
    ///
    /// - Parameter tx: The transaction to be evaluated.
    /// - Returns: A dictionary mapping redeemer strings to execution units.
    func evaluateTx(tx: Transaction) async throws -> [String: ExecutionUnits]

    /// Evaluate execution units of a transaction.
    ///
    /// - Parameter cbor: The serialized transaction to be evaluated.
    /// - Returns: A dictionary mapping redeemer strings to execution units.
    func evaluateTxCBOR(cbor: Data) async throws -> [String: ExecutionUnits]

    /// Get the stake address information.
    /// - Parameter address: The stake address.
    /// - Returns: List of `StakeAddressInfo` object.
    func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo]

    /// Get the list of stake pools on the chain.
    /// - Returns: List of `PoolOperator` objects.
    func stakePools() async throws -> [PoolOperator]

    /// Get the KES period information of a stake pool from a given operational certificate and/or pool id.
    /// - Parameters:
    ///   - pool: The pool operator's ID as a Bech32 string. Optional if `opCert` is provided.
    ///   - opCert: The operational certificate as a CBOR-encoded byte array. Optional if `pool` is provided.
    /// - Returns: The KES period information, including the current KES period and the remaining KES periods before the certificate expires.
    func kesPeriodInfo(pool: PoolOperator?, opCert: OperationalCertificate?) async throws
        -> KESPeriodInfo

    /// Get the stake pool information.
    /// - Parameter poolId: The pool ID (Bech32).
    /// - Returns: `StakePoolInfo` object.
    func stakePoolInfo(poolId: String) async throws -> StakePoolInfo

    /// Get the stake pool information.
    /// - Parameters:
    ///   - poolId: The pool ID (Bech32).
    ///   - strict: When `true`, the pool's off-chain metadata is downloaded and its
    ///     hash verified, and any failure (unreachable URL or hash mismatch) is fatal.
    ///     When `false` (the default behaviour of the single-argument overload),
    ///     metadata problems are tolerated so the on-chain parameters can still be
    ///     returned.
    /// - Returns: `StakePoolInfo` object.
    func stakePoolInfo(poolId: String, strict: Bool) async throws -> StakePoolInfo

    /// Get the treasury balance.
    /// - Returns: The current balance of the treasury as a `Coin` object.
    /// - Throws: An error if the treasury balance cannot be retrieved.
    func treasury() async throws -> Coin
    
    /// Get the DRep information.
    /// - Parameter drep: The `DRep` object.
    /// - Returns: The `DRepInfo` object containing information about the DRep.
    func drepInfo(drep: DRep) async throws -> DRepInfo
    
    /// Get the governance action information for a given governance action ID.
    /// - Parameter govActionID: The identifier of the governance action.
    /// - Returns: The `GovActionInfo` object containing information about the governance action.
    func govActionInfo(govActionID: GovActionID) async throws -> GovActionInfo
    
    /// Get the committee member information for a given committee member credential.
    /// - Parameter cold: The `CommitteeColdCredential` object representing the committee member.
    /// - Returns: The `CommitteeMemberInfo` object containing information about the committee member.
    func committeeMemberInfo(cold: CommitteeColdCredential) async throws -> CommitteeMemberInfo

    /// Get the committee member information identified by an authorized hot credential.
    /// - Parameter hot: The `CommitteeHotCredential` the member has authorized.
    /// - Returns: The `CommitteeMemberInfo` object containing information about the committee member.
    func committeeMemberInfo(hot: CommitteeHotCredential) async throws -> CommitteeMemberInfo

    /// Get the votes recorded against a single governance action, split by voter class.
    /// - Parameter govActionID: The identifier of the governance action.
    /// - Returns: A `GovActionVotes` aggregate carrying the proposal procedure plus the
    ///   three vote arrays (committee, DRep, stake-pool).
    func govActionVotes(govActionID: GovActionID) async throws -> GovActionVotes

    /// Get all active governance proposals with their votes.
    /// Equivalent of `cardano-cli query gov-state --output-json | jq .proposals` shaped
    /// for in-memory filtering by the caller.
    /// - Returns: One `GovActionVotes` per active proposal.
    /// - Throws: ``IncompleteListError``, which carries every other action, from the backends
    ///   that read the actions one by one, when what they are sent for one cannot be read.
    func govActionsAll() async throws -> [GovActionVotes]

    /// The governance actions that can still be voted on this epoch: not
    /// ratified, enacted, dropped or expired, and not past their expiry.
    /// Lighter than ``govActionsAll()``: no votes are fetched, so backends
    /// that list proposals over HTTP do not make a request per proposal for
    /// them.
    /// - Returns: One `OpenGovAction` per open proposal, newest first where
    ///   the backend orders them.
    func openGovActions() async throws -> [OpenGovAction]

    /// Effective stake delegated to each DRep this epoch.
    /// Maps to `cardano-cli query drep-stake-distribution --all-dreps`.
    /// - Returns: One `DRepStakeEntry` (from SwiftCardanoNetwork) per DRep.
    func drepStakeDistribution() async throws -> [SwiftCardanoNetwork.DRepStakeEntry]

    /// Effective stake delegated to each stake pool this epoch.
    /// Maps to `cardano-cli query spo-stake-distribution --all-spos`.
    /// - Returns: One `SPOStakeEntry` (from SwiftCardanoNetwork) per pool.
    func spoStakeDistribution() async throws -> [SwiftCardanoNetwork.SPOStakeEntry]

    /// Full constitutional committee state: cold→hot authorizations, term expirations,
    /// and active quorum threshold.
    /// Maps to `cardano-cli query committee-state --output-json`.
    /// - Returns: A `CommitteeStateInfo`.
    func committeeState() async throws -> CommitteeStateInfo
}

// MARK: - Default Implementation
public extension ChainContext {
    /// Submit a transaction to the blockchain.
    ///
    /// - Parameter tx: The transaction to be submitted, as a `Transaction`, CBOR bytes or
    ///   a CBOR hex string.
    /// - Returns: The transaction id as a hex string.
    /// - Throws: An error, usually a ``CardanoChainError``, when the transaction cannot be
    ///   decoded or the backend rejects it; which case depends on the backend.
    func submitTx(tx: TransactionData) async throws -> String {
        switch tx {
        case .transaction(let transaction):
            return try await submitTxCBOR(cbor: transaction.toCBORData())
        case .bytes(let data):
            return try await submitTxCBOR(cbor: data)
        case .string(let string):
            return try await submitTxCBOR(cbor: LedgerValues.hexBytes(string, "transaction CBOR"))
        }
    }

    /// Evaluate execution units of a transaction.
    ///
    /// - Parameter tx: The transaction to be evaluated.
    /// - Returns: A dictionary mapping redeemer strings to execution units.
    func evaluateTx(tx: Transaction) async throws -> [String: ExecutionUnits] {
        return try await evaluateTxCBOR(cbor: tx.toCBORData())
    }

    /// A transaction already on chain, decoded, and checked against the id asked for.
    ///
    /// The checks are what the transaction's own bytes can prove:
    /// - its id, the hash of the body, is `hash`;
    /// - its auxiliary data hashes to the body's `auxiliaryDataHash`, and is
    ///   absent when the body commits to none;
    /// - every vkey witness is a valid signature over the id.
    ///
    /// The `valid` flag is not covered by the id or any witness: it is what the
    /// backend asserts about phase-two validation. Bootstrap witnesses are not
    /// checked, and a witness the backend dropped cannot be detected.
    ///
    /// - Throws: ``CardanoChainError/valueError(_:)`` when the bytes do not decode
    ///   or fail one of the checks.
    func transaction(hash: TransactionId) async throws -> Transaction {
        let cbor = try await transactionCBOR(hash: hash)
        let transaction: Transaction
        do {
            transaction = try Transaction.fromCBOR(data: cbor)
        } catch {
            throw CardanoChainError.valueError("Transaction \(hash) did not decode: \(error)")
        }
        guard transaction.id == hash else {
            throw CardanoChainError.valueError(
                "The backend returned transaction \(transaction.id?.description ?? "?") for \(hash)"
            )
        }
        let committed = transaction.transactionBody.auxiliaryDataHash
        let actual: AuxiliaryDataHash?
        do {
            actual = try transaction.auxiliaryDataHash()
        } catch {
            throw CardanoChainError.valueError("The auxiliary data of transaction \(hash) did not hash: \(error)")
        }
        guard committed == actual else {
            throw CardanoChainError.valueError(
                "The backend returned auxiliary data for transaction \(hash) that its body does not commit to"
            )
        }
        for witness in transaction.transactionWitnessSet.vkeyWitnesses?.asList ?? [] {
            let signed = (try? witness.vkey.verify(signature: witness.signature, data: hash.payload)) ?? false
            guard signed else {
                throw CardanoChainError.valueError(
                    "The backend returned a vkey witness for transaction \(hash) that does not sign it"
                )
            }
        }
        return transaction
    }

    /// How to turn this chain's slots into POSIX time, which a Plutus script
    /// needs to see a validity interval — read from the genesis parameters, or
    /// `nil` when they do not say enough to be sure.
    func slotTimeline() async throws -> SlotTimeline? {
        SlotTimeline.forChain(genesis: try await genesisParameters())
    }

    /// Evaluate execution units of a transaction locally via the UPLC CEK machine.
    ///
    /// This is a backend-agnostic helper. CardanoCLI and NodeSocket, which have no remote
    /// evaluator, call it from their `evaluateTxCBOR(cbor:)`, as UTxO RPC does when the
    /// server cannot evaluate; on those contexts `evaluateTx(tx:)` already evaluates
    /// locally. Call it yourself when you already hold the resolved UTxOs for
    /// `tx.transactionBody.inputs + referenceInputs` and the protocol parameters, or to
    /// evaluate without asking a remote server.
    ///
    /// - Parameters:
    ///   - tx: The transaction to evaluate.
    ///   - resolvedInputs: UTxOs corresponding to every regular and reference input
    ///     consumed by the transaction.
    ///   - protocolParameters: Current protocol parameters, used to seed `PhaseTwo`.
    ///   - slotTimeline: How to turn slots into POSIX time. A transaction with a
    ///     validity interval cannot be evaluated without one; see ``slotTimeline()``.
    /// - Returns: A dictionary mapping `"<tag>:<index>"` redeemer keys to consumed
    ///   `ExecutionUnits`, one entry for every redeemer.
    /// - Throws: ``CardanoChainError/transactionFailed(_:)`` listing every redeemer
    ///   whose script failed, or every script that has to run and has no redeemer,
    ///   and ``CardanoChainError/valueError(_:)`` when the
    ///   evaluator reports no budget for a redeemer, rather than a partial result.
    func evaluateTx(
        tx: Transaction,
        resolvedInputs: [UTxO],
        protocolParameters: ProtocolParameters,
        slotTimeline: SlotTimeline? = nil
    ) async throws -> [String: ExecutionUnits] {
        let phaseTwo = try PhaseTwo(protocolParameters: protocolParameters, slotTimeline: slotTimeline)
        let result = try await phaseTwo.evaluate(transaction: tx, resolvedInputs: resolvedInputs)

        let redeemers: [Redeemer] = Self.extractRedeemers(from: tx)

        // `description()`, the name the transaction builder keys on: string
        // interpolation of a `RedeemerTag` gives its JSON form instead.
        func key(_ r: RedeemerResult) -> String {
            guard r.index < redeemers.count else { return "unknown:\(r.index)" }
            let original = redeemers[r.index]
            return "\(original.tag.map { $0.description() } ?? "unknown"):\(original.index)"
        }

        let failed = result.redeemers.filter { !$0.passed }
        guard failed.isEmpty else {
            throw CardanoChainError.transactionFailed(
                "Transaction evaluation failed: " + failed.map { r in
                    "\(key(r)): \(r.error.map { "\($0)" } ?? "failed")"
                }.joined(separator: "; ")
            )
        }

        // A script that has to run but has no redeemer has no entry above. The ledger
        // refuses the transaction, and the caller would get one budget too few.
        guard result.missingRedeemers.isEmpty else {
            throw CardanoChainError.transactionFailed(
                "Transaction evaluation failed: no redeemer for " + result.missingRedeemers.map { missing in
                    "\(missing.tag.description()):\(missing.index) (script \(missing.scriptHash.toHex))"
                }.joined(separator: "; ")
            )
        }

        var out: [String: ExecutionUnits] = [:]
        for r in result.redeemers {
            guard r.index < redeemers.count, let consumed = r.consumedBudget else {
                throw CardanoChainError.valueError("Evaluation returned no budget for redeemer \(key(r))")
            }
            let key = key(r)
            out[key] = ExecutionUnits(
                mem: max(0, consumed.mem),
                steps: max(0, consumed.cpu)
            )
        }
        return out
    }

    /// The redeemers of a transaction's witness set, in the order `PhaseTwo`
    /// evaluates them, each with its tag and index.
    static func extractRedeemers(from tx: Transaction) -> [Redeemer] {
        PhaseTwo.redeemers(of: tx)
    }
    
    func chainTip() async throws -> ChainTip {
        throw CardanoChainError.notImplemented("chainTip() is not implemented for \(Self.self).")
    }

    func utxos(address: Address) async throws -> [UTxO] {
        throw CardanoChainError.notImplemented("utxos(address:) is not implemented for \(Self.self).")
    }
    
    func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        throw CardanoChainError.notImplemented("utxo(input:) is not implemented for \(Self.self).")
    }
    
    func submitTxCBOR(cbor: Data) async throws -> String {
        throw CardanoChainError.notImplemented("submitTxCBOR(cbor:) is not implemented for \(Self.self).")
    }

    func transactionCBOR(hash: TransactionId) async throws -> Data {
        throw CardanoChainError.notImplemented("transactionCBOR(hash:) is not implemented for \(Self.self).")
    }
    
    func evaluateTxCBOR(cbor: Data) async throws -> [String: ExecutionUnits] {
        throw CardanoChainError.notImplemented("evaluateTxCBOR(cbor:) is not implemented for \(Self.self).")
    }
    
    func stakeAddressInfo(address: Address) async throws -> [StakeAddressInfo] {
        throw CardanoChainError.notImplemented("stakeAddressInfo(address:) is not implemented for \(Self.self).")
    }
    
    func stakePools() async throws -> [PoolOperator] {
        throw CardanoChainError.notImplemented("stakePools() is not implemented for \(Self.self).")
    }
    
    func kesPeriodInfo(pool: PoolOperator?, opCert: OperationalCertificate?) async throws -> KESPeriodInfo {
        throw CardanoChainError.notImplemented("kesPeriodInfo(pool:opCert:) is not implemented for \(Self.self).")
    }
    
    func stakePoolInfo(poolId: String) async throws -> StakePoolInfo {
        throw CardanoChainError.notImplemented("stakePoolInfo(poolId:) is not implemented for \(Self.self).")
    }

    /// Default: the single-argument overload when `strict` is `false`.
    ///
    /// A strict lookup promises that the pool's off-chain metadata was downloaded
    /// and its hash verified, which the single-argument overload does not do, so
    /// the default throws ``CardanoChainError/notImplemented(_:)`` when `strict`
    /// is `true` rather than return unverified metadata. Backends that verify
    /// metadata (Koios, cardano-cli, Yaci DevKit) override this, and Kupo and
    /// UTxO RPC forward it to their wrapped context.
    func stakePoolInfo(poolId: String, strict: Bool) async throws -> StakePoolInfo {
        guard !strict else {
            throw CardanoChainError.notImplemented(
                "stakePoolInfo(poolId:strict:) with strict verification is not implemented for \(Self.self)."
            )
        }
        return try await stakePoolInfo(poolId: poolId)
    }

    func treasury() async throws -> Coin {
        throw CardanoChainError.notImplemented("treasury() is not implemented for \(Self.self).")
    }
    
    func drepInfo(drep: DRep) async throws -> DRepInfo {
        throw CardanoChainError.notImplemented("drepInfo(drep:) is not implemented for \(Self.self).")
    }
    
    func govActionInfo(govActionID: GovActionID) async throws -> GovActionInfo {
        throw CardanoChainError.notImplemented("govActionInfo(govActionID:) is not implemented for \(Self.self).")
    }
    
    func committeeMemberInfo(cold: CommitteeColdCredential) async throws -> CommitteeMemberInfo {
        throw CardanoChainError.notImplemented("committeeMemberInfo(cold:) is not implemented for \(Self.self).")
    }

    func committeeMemberInfo(hot: CommitteeHotCredential) async throws -> CommitteeMemberInfo {
        throw CardanoChainError.notImplemented("committeeMemberInfo(hot:) is not implemented for \(Self.self).")
    }

    func govActionVotes(govActionID: GovActionID) async throws -> GovActionVotes {
        throw CardanoChainError.notImplemented("govActionVotes(govActionID:) is not implemented for \(Self.self).")
    }

    func govActionsAll() async throws -> [GovActionVotes] {
        throw CardanoChainError.notImplemented("govActionsAll() is not implemented for \(Self.self).")
    }

    /// Filters ``govActionsAll()``: right for backends that read the ledger's
    /// governance state in one query (a node, Ogmios, cardano-cli), where
    /// listing every action costs no more than listing the open ones.
    func openGovActions() async throws -> [OpenGovAction] {
        let epoch = try LedgerValues.integer(try await self.epoch(), as: UInt64.self, "current epoch")
        return try await govActionsAll().compactMap { action in
            guard action.status == nil, OpenGovAction.isOpen(expiresAfter: action.expiresAfter, in: epoch) else { return nil }
            return OpenGovAction(
                govActionId: action.govActionId,
                type: OpenGovAction.code(of: action.govAction),
                deposit: action.deposit,
                anchor: action.anchor,
                proposedIn: action.proposedIn,
                expiresAfter: action.expiresAfter
            )
        }
    }

    func drepStakeDistribution() async throws -> [SwiftCardanoNetwork.DRepStakeEntry] {
        throw CardanoChainError.notImplemented("drepStakeDistribution() is not implemented for \(Self.self).")
    }

    func spoStakeDistribution() async throws -> [SwiftCardanoNetwork.SPOStakeEntry] {
        throw CardanoChainError.notImplemented("spoStakeDistribution() is not implemented for \(Self.self).")
    }

    func committeeState() async throws -> CommitteeStateInfo {
        throw CardanoChainError.notImplemented("committeeState() is not implemented for \(Self.self).")
    }
}

// MARK: - StringConvertible Implementation
extension ChainContext {
    public var description: String {
        return name
    }

    public var debugDescription: String {
        return "ChainContext(name: \(name), networkId: \(networkId))"
    }
}
