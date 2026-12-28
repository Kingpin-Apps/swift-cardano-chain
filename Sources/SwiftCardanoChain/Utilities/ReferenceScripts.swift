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

/// A request that a provider refused or failed: any status other than 200 and 404.
///
/// It says nothing about the script asked for, and the next request would meet the same.
/// So it ends the read of a whole list, which throws ``error``.
struct NoAnswer: Error {
    let error: CardanoChainError

    /// `error`, as what the status of the reply makes of it: only a 404 is an answer.
    static func refusal(status: Int, _ error: CardanoChainError) -> any Error {
        status == 404 ? error : NoAnswer(error: error)
    }

    /// Runs `operation`, throwing the error for the caller of this package in place of this one.
    static func unwrapped<T>(
        isolation: isolated (any Actor)? = #isolation, _ operation: () async throws -> T
    ) async throws -> T {
        do {
            return try await operation()
        } catch let refused as NoAnswer {
            throw refused.error
        }
    }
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
        try await NoAnswer.unwrapped {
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
    /// not keep the bytes, so an unusual encoding has another hash there. A native script is
    /// therefore read from the CBOR of the transaction that made the output. Not every
    /// server has that; the JSON is then enough for a script written the usual way.
    ///
    /// - Parameters:
    ///   - listed: Reads the script as the provider gives it, checked against `hash`; `nil`
    ///     for a native script that only `nativeJSON` reads. When it fails, the transaction
    ///     is read too.
    ///   - transactionCBOR: The bytes of the transaction with a given id.
    ///   - nativeJSON: Reads a native script's JSON, for when `listed` returned `nil`.
    /// - Throws: ``UnreadableScript`` when none gives a script with that hash. A request
    ///   that got no answer throws as it is: that says nothing about the script.
    static func script(
        hash: String, of output: TransactionInput,
        isolation: isolated (any Actor)? = #isolation,
        listed: () async throws -> ScriptType?,
        transactionCBOR: (TransactionId) async throws -> Data,
        nativeJSON: () async throws -> any Encodable = {
            throw CardanoChainError.valueError("the provider has none")
        }
    ) async throws -> ScriptType {
        var failure = ""
        var isNative = false
        do {
            if let script = try await listed() { return script }
            isNative = true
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
            failure += "in its transaction: \(error)"
        }
        guard isNative else { throw UnreadableScript(hash: hash, reason: failure) }
        do {
            return try await DeepStack.run {
                try nativeScript(json: await nativeJSON(), hash: hash)
            }
        } catch where !gotNoAnswer(error) {
            throw UnreadableScript(hash: hash, reason: "\(failure); from its JSON: \(error)")
        }
    }

    /// The native script `json` describes, when written the usual way it has that `hash`.
    static func nativeScript(json: any Encodable, hash: String) throws -> ScriptType {
        // `NativeScript.fromJSON` is the entry point that understands the `{"type": "sig", …}`
        // shape; decoding the type directly goes through its CBOR representation instead.
        let text = String(decoding: try JSONEncoder().encode(json), as: UTF8.self)
        // Read back from its bytes, which it then keeps. Writing them takes a call for every
        // level, and the thread that hashes the script later can have less room than this one.
        let script = try NativeScript.fromCBOR(data: NativeScript.fromJSON(text).toCBORData())
        return try LedgerValues.checkedScript(.nativeScript(script), hash: hash, "native script")
    }

    /// Whether `error` is a request that was cancelled, never answered, or refused.
    static func gotNoAnswer(_ error: any Error) -> Bool {
        // A reply that ``JSONDepthMiddleware`` refused did arrive.
        if let failed = error as? ClientError, !(failed.underlyingError is CardanoChainError) {
            // The body of a refusal is often not the JSON the API's document promises, and
            // then the client throws here with the reply, or with none when there was none.
            guard let status = failed.response?.status.code, status == 200 || status == 404 else { return true }
        }
        let cause = (error as? ClientError)?.underlyingError ?? error
        return cause is CancellationError || cause is URLError || cause is NoAnswer
    }
}
