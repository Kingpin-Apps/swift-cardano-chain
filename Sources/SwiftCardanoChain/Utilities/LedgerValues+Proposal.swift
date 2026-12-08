import Foundation
import SwiftCardanoCore

extension LedgerValues {
    /// The proposal procedure a governance action id names, read from the
    /// bytes of the transaction that made it.
    ///
    /// Providers that describe an action in their own JSON shapes are read
    /// through the ledger's own encoding instead, so the action, deposit,
    /// return account and anchor are exactly what is on chain.
    ///
    /// - Throws: ``CardanoChainError/valueError(_:)`` when the bytes are not
    ///   the transaction `id` names, or it has no proposal at that index.
    static func proposal(
        _ id: GovActionID, inTransaction cbor: Data, _ what: String
    ) throws -> ProposalProcedure {
        let transaction: Transaction
        do {
            transaction = try Transaction.fromCBOR(data: cbor)
        } catch {
            throw CardanoChainError.valueError("\(what): transaction \(id.transactionID) does not decode: \(error)")
        }
        let body = transaction.transactionBody
        guard try body.id.payload == id.transactionID.payload else {
            throw CardanoChainError.valueError(
                "\(what): the transaction sent for \(id.transactionID) has another hash")
        }
        let procedures = body.proposalProcedures?.elementsOrdered ?? []
        guard Int(id.govActionIndex) < procedures.count else {
            throw CardanoChainError.valueError(
                "\(what): transaction \(id.transactionID) has \(procedures.count) proposals, none at index \(id.govActionIndex)")
        }
        return procedures[Int(id.govActionIndex)]
    }
}
