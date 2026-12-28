import BigInt
import Foundation
import SwiftCardanoCore

/// Checks that a provider's reply is about what was asked, and agrees with itself.
extension LedgerValues {

    // MARK: Identity

    /// The identifier a reply gives, which has to be the requested one.
    ///
    /// The one rule for every record a provider returns for an id: the reply names what
    /// it is about, and that is what was asked for. A reply that names something else, or
    /// nothing, throws, since the caller could not tell. Pass decoded values: most ids
    /// have more than one text form.
    @discardableResult
    static func same<T: Equatable>(
        _ reply: T?, as requested: T, _ what: @autoclosure () -> String
    ) throws -> T {
        let what = what()
        let reply = try required(reply, what)
        guard reply == requested else {
            throw CardanoChainError.valueError("\(what): the reply is for \(reply), not the requested \(requested)")
        }
        return reply
    }

    /// Checks that a reply names the output `input` does.
    static func sameOutput(
        txHash: String?, index: (some BinaryInteger)?, as input: TransactionInput, _ what: @autoclosure () -> String
    ) throws {
        let what = what()
        try same(
            txHash.map { try hash(hex: $0, as: TransactionId.self, "\(what) transaction id") },
            as: input.transactionId, "\(what) transaction id")
        try same(index.map { try integer($0, as: UInt64.self, "\(what) output index") },
                 as: UInt64(input.index), "\(what) output index")
    }

    /// The address a reply gives for an output or an account, which has to be the requested one.
    @discardableResult
    static func sameAddress(
        _ text: String?, as requested: Address, _ what: @autoclosure () -> String
    ) throws -> Address {
        try same(text.map { try Address(from: .string($0)) }, as: requested, what())
    }

    /// Checks that a reply names the pool `requested` does. Either can be bech32 or hex.
    static func samePool(_ text: String?, as requested: String, _ what: @autoclosure () -> String) throws {
        try same(
            text.map { try PoolOperator(from: $0).poolKeyHash.payload.toHex },
            as: try PoolOperator(from: requested).poolKeyHash.payload.toHex, what())
    }

    // MARK: Lists

    /// Checks that a list names each item once.
    ///
    /// A list read page by page repeats an item when it changed in between, and has
    /// then most likely lost another.
    static func unrepeated(_ ids: some Sequence<some Hashable>, _ what: @autoclosure () -> String) throws {
        var seen: Set<AnyHashable> = []
        for id in ids where !seen.insert(AnyHashable(id)).inserted {
            throw CardanoChainError.operationError("\(what()): the list names \(id) twice; refusing to return it")
        }
    }

    // MARK: Transactions

    /// The output `input` names, from the bytes of its transaction, or `nil` when the
    /// transaction has no such output.
    ///
    /// - Throws: ``CardanoChainError/valueError(_:)`` when the bytes are not that transaction.
    static func output(
        _ input: TransactionInput, inTransaction cbor: Data, _ what: @autoclosure () -> String
    ) throws -> TransactionOutput? {
        let what = what()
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
        if index < body.outputs.count { return body.outputs[index] }
        // A failed transaction's collateral return comes right after its regular outputs.
        return index == body.outputs.count ? body.collateralReturn : nil
    }

    // MARK: Hashes

    /// `script`, or an error when it does not hash to `hash`.
    static func checkedScript(
        _ script: ScriptType, hash: String, _ what: @autoclosure () -> String
    ) throws -> ScriptType {
        let actual = try SwiftCardanoCore.scriptHash(script: script).payload.toHex
        guard actual == hash.lowercased() else {
            throw CardanoChainError.valueError("\(what()) hashes to \(actual), not the requested \(hash)")
        }
        return script
    }

    /// Datum bytes a provider returned, checked against the hash they were listed or
    /// requested under: Blake2b-256 of the exact bytes must equal `hex`.
    static func checkedDatum(_ bytes: Data, hash hex: String, _ what: @autoclosure () -> String) throws -> Data {
        let actual: String
        do {
            actual = try RawPlutusData.fromCBOR(data: bytes).hash().payload.toHex
        } catch {
            throw CardanoChainError.valueError("\(what()) \(hex) is not Plutus data: \(error)")
        }
        guard actual == hex.lowercased() else {
            throw CardanoChainError.valueError("\(what()) listed as \(hex) hashes to \(actual)")
        }
        return bytes
    }

    /// The datum option of an output whose inline datum a provider gives as `bytes`, the
    /// Plutus data as it was written.
    ///
    /// The option keeps the bytes. The ledger hashes a datum over them, and the same datum
    /// can be written in several ways, so one encoded again can have another hash.
    ///
    /// - Parameter hash: The datum hash the provider lists for the same output, if any. It
    ///   must be the hash of `bytes`.
    static func inlineDatum(
        _ bytes: Data, hash: String? = nil, _ what: @autoclosure () -> String
    ) throws -> DatumOption {
        let what = what()
        let option: DatumOption
        let actual: DatumHash?
        do {
            // [1, #6.24(bytes .cbor plutus_data)], the length in the fewest bytes.
            let length = withUnsafeBytes(of: UInt64(bytes.count).bigEndian) { Data($0) }
            let head: Data
            switch bytes.count {
            case ..<0x18: head = Data([0x40 | UInt8(bytes.count)])
            case ..<0x100: head = [0x58] + length.suffix(1)
            case ..<0x1_0000: head = [0x59] + length.suffix(2)
            default: head = [0x5a] + length.suffix(4)
            }
            option = try DatumOption.fromCBOR(data: [0x82, 0x01, 0xd8, 0x18] + head + bytes)
            actual = try option.inlineDatumHash()
        } catch {
            throw CardanoChainError.valueError("\(what) is not Plutus data: \(error)")
        }
        if let hash, let actual, actual.payload.toHex != hash.lowercased() {
            throw CardanoChainError.valueError("\(what) listed as \(hash) hashes to \(actual.payload.toHex)")
        }
        return option
    }

    /// The hash a pool registered for its metadata file, from hex.
    ///
    /// The ledger takes a pool certificate whose metadata hash is shorter than 32 bytes.
    /// No file can match one, so it fails a strict lookup, but it is not a corrupt reply.
    static func poolMetadataHash(hex: String, _ what: @autoclosure () -> String) throws -> PoolMetadataHash {
        let what = what()
        let data = try hexBytes(hex, what)
        guard data.count <= PoolMetadataHash.maxSize else {
            throw CardanoChainError.valueError("\(what): \(hex) is longer than \(PoolMetadataHash.maxSize) bytes")
        }
        return PoolMetadataHash(payload: data)
    }

    // MARK: Evaluation

    /// A budget a provider reports for a script. Execution units are natural numbers, so
    /// one that is missing or negative throws.
    static func executionUnits(
        mem: (some BinaryInteger)?, steps: (some BinaryInteger)?, _ what: @autoclosure () -> String
    ) throws -> ExecutionUnits {
        let what = what()
        func natural(_ value: (some BinaryInteger)?, _ what: String) throws -> Int64 {
            try integer(integer(required(value, what), as: UInt64.self, what), what)
        }
        return ExecutionUnits(mem: try natural(mem, "\(what) memory"), steps: try natural(steps, "\(what) steps"))
    }

    /// The result of a remote evaluation, once it is complete: one budget for every
    /// redeemer of the transaction that was submitted, and none for anything else.
    ///
    /// A provider that left a redeemer out, or evaluated another transaction, throws
    /// rather than leaving the caller with a budget it does not know is missing. A
    /// transaction without redeemers gives an empty result.
    static func completeEvaluation(
        _ budgets: [(key: String, units: ExecutionUnits)], of cbor: Data, _ what: @autoclosure () -> String
    ) throws -> [String: ExecutionUnits] {
        let what = what()
        let transaction: Transaction
        do {
            transaction = try Transaction.fromCBOR(data: cbor)
        } catch {
            throw CardanoChainError.invalidArgument("\(what): the CBOR is not a transaction: \(error)")
        }
        var units: [String: ExecutionUnits] = [:]
        for (key, budget) in budgets where units.updateValue(budget, forKey: key) != nil {
            throw CardanoChainError.transactionFailed("\(what) has two budgets for \(key)")
        }
        let expected = Set(redeemerKeys(of: transaction))
        let reported = Set(units.keys)
        guard reported == expected else {
            let missing = expected.subtracting(reported).sorted()
            let foreign = reported.subtracting(expected).sorted()
            throw CardanoChainError.transactionFailed(
                "\(what) is not complete: no budget for \(missing), and one for \(foreign), not in the transaction")
        }
        return units
    }
}
