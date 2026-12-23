import Foundation
import SwiftCardanoCore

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
        var found: [String: ScriptType] = [:]
        var missing: [String] = []
        for hash in Set(hashes) {
            if let script = scripts[hash] { found[hash] = script } else { missing.append(hash) }
        }
        try await withThrowingTaskGroup(of: (String, ScriptType).self) { group in
            var left = missing.makeIterator()
            for _ in 0..<Self.workers {
                guard let hash = left.next() else { break }
                group.addTask { (hash, try await fetch(hash)) }
            }
            while let (hash, script) = try await group.next() {
                found[hash] = script
                // Kept at once, so a failure elsewhere does not lose it.
                keep(script, hash)
                if let next = left.next() {
                    group.addTask { (next, try await fetch(next)) }
                }
            }
        }
        return found
    }

    private func keep(_ script: ScriptType, _ hash: String) {
        if scripts.count >= capacity { scripts.removeAll() }
        scripts[hash] = script
    }
}
