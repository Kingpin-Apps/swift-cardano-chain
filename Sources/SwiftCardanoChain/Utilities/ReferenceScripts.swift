import Foundation
import OpenAPIRuntime
import SwiftCardanoCore

/// A reference script its provider answered for, but in no form that gives its hash.
struct UnreadableScript: Error, CustomStringConvertible, LocalizedError {
    let hash: String
    let reason: String

    var description: String { "reference script \(hash) cannot be read: \(reason)" }
    var errorDescription: String? { description }
}

/// Reference scripts read by hash, each one once and several at a time.
///
/// Some providers name a UTxO's script only by its hash, so an address with many
/// reference scripts takes one or more requests for each. A script never changes
/// under its hash, so those already read are kept.
actor ReferenceScripts {
    /// Scripts read at once: few enough for the providers' rate limits.
    static let workers = 8

    private let capacity: Int
    private var scripts: [String: ScriptType] = [:]

    init(capacity: Int = 10_000) {
        self.capacity = max(capacity, 1)
    }

    /// The script of every hash in `hashes`.
    ///
    /// - Parameters:
    ///   - hashes: The script hashes; repeats are read once.
    ///   - fetch: Reads one script by its hash.
    /// - Throws: Whatever `fetch` threw first; the reads still to do are cancelled.
    func read(
        _ hashes: [String], fetch: @escaping @Sendable (String) async throws -> ScriptType
    ) async throws -> [String: ScriptType] {
        let (found, unreadable) = try await readAll(hashes, fetch: fetch)
        if let first = unreadable.values.min(by: { $0.hash < $1.hash }) { throw first }
        return found
    }

    /// The script of every hash in `hashes`, and those that cannot be read.
    ///
    /// - Throws: Whatever `fetch` threw first, other than ``UnreadableScript``,
    ///   which leaves the other scripts to be read.
    func readAll(
        _ hashes: [String], fetch: @escaping @Sendable (String) async throws -> ScriptType
    ) async throws -> (scripts: [String: ScriptType], unreadable: [String: UnreadableScript]) {
        var found: [String: ScriptType] = [:]
        var unreadable: [String: UnreadableScript] = [:]
        var missing: [String] = []
        for hash in Set(hashes) {
            if let script = scripts[hash] { found[hash] = script } else { missing.append(hash) }
        }
        @Sendable func attempt(_ hash: String) async throws -> (String, Result<ScriptType, UnreadableScript>) {
            do {
                return (hash, .success(try await fetch(hash)))
            } catch let error as UnreadableScript {
                return (hash, .failure(error))
            }
        }
        try await withThrowingTaskGroup(of: (String, Result<ScriptType, UnreadableScript>).self) { group in
            var left = missing.makeIterator()
            for _ in 0..<Self.workers {
                guard let hash = left.next() else { break }
                group.addTask { try await attempt(hash) }
            }
            while let (hash, result) = try await group.next() {
                switch result {
                case .success(let script):
                    found[hash] = script
                    // Kept at once, so a failure elsewhere does not lose it.
                    keep(script, hash)
                case .failure(let error):
                    unreadable[hash] = error
                }
                if let next = left.next() {
                    group.addTask { try await attempt(next) }
                }
            }
        }
        return (found, unreadable)
    }

    private func keep(_ script: ScriptType, _ hash: String) {
        if scripts.count >= capacity { scripts.removeAll() }
        scripts[hash] = script
    }

    // MARK: - Reading one script

    /// The script `hash` names, which `output` carries.
    ///
    /// A script's hash covers the bytes it was written in. A Plutus script's bytes come from
    /// the provider's script routes. For a native script those give only JSON, which does
    /// not keep the bytes, so an unusual encoding has another hash there. Nor is it safe to
    /// read: whoever wrote the script chose how deep it nests, and a decoder that calls
    /// itself for every level runs out of stack. A native script is therefore read from the
    /// CBOR of the transaction that made the output.
    ///
    /// - Parameters:
    ///   - plutus: Reads a Plutus script from the script routes, checked against `hash`;
    ///     `nil` for a native script. When it fails, the transaction is read too.
    ///   - transactionCBOR: The bytes of the transaction with a given id.
    /// - Throws: ``UnreadableScript`` when neither gives a script with that hash. A request
    ///   that got no answer throws as it is: that says nothing about the script.
    static func script(
        hash: String, of output: TransactionInput,
        isolation: isolated (any Actor)? = #isolation,
        plutus: () async throws -> ScriptType?,
        transactionCBOR: (TransactionId) async throws -> Data
    ) async throws -> ScriptType {
        var failure = ""
        do {
            if let script = try await plutus() { return script }
        } catch where !gotNoAnswer(error) {
            failure = "\(error); "
        }
        do {
            let what = "transaction \(output.transactionId)"
            let cbor = try await transactionCBOR(output.transactionId)
            guard let script = try LedgerValues.output(output, inTransaction: cbor, what)?.script else {
                throw CardanoChainError.valueError("\(what) has no script on output \(output.index)")
            }
            return try LedgerValues.checkedScript(script, hash: hash, "script of \(output)")
        } catch where !gotNoAnswer(error) {
            throw UnreadableScript(hash: hash, reason: "\(failure)in its transaction: \(error)")
        }
    }

    /// Whether `error` is a request that was cancelled or never answered.
    static func gotNoAnswer(_ error: any Error) -> Bool {
        let cause = (error as? ClientError)?.underlyingError ?? error
        return cause is CancellationError || cause is URLError
    }
}
