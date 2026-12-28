import Foundation
import SwiftCardanoCore

/// The download of the metadata file a pool's certificate names.
///
/// The pool's operator runs the server the file is on, and could keep a caller
/// waiting: a request timeout starts again with every byte that arrives. So the whole
/// download has one short time limit. It is a race with a timer, not
/// `timeoutIntervalForResource`, which Foundation on Linux ignores.
enum PoolMetadataDownload {
    /// The time the whole download may take.
    @TaskLocal static var limit: Duration = .seconds(5)

    /// The metadata at `url`, checked against `hash`.
    ///
    /// - Parameter strict: Whether a file that cannot be downloaded in time, or does not
    ///   match, throws. When `false`, what is on chain is returned instead: the URL and
    ///   the hash alone.
    static func metadata(url: Url, hash: PoolMetadataHash, strict: Bool) async throws -> PoolMetadata {
        do {
            return try await fetch(url: url, hash: hash)
        } catch where !strict {
            // The caller gave up, rather than the server.
            try Task.checkCancellation()
            return try PoolMetadata(url: url, poolMetadataHash: hash)
        }
    }

    private static func fetch(url: Url, hash: PoolMetadataHash) async throws -> PoolMetadata {
        guard hash.payload.count == PoolMetadataHash.maxSize else {
            throw CardanoChainError.valueError(
                "Pool metadata hash \(hash.payload.toHex) is not \(PoolMetadataHash.maxSize) bytes, so no file matches it")
        }
        let limit = limit
        return try await withThrowingTaskGroup(of: PoolMetadata.self) { group in
            // The download ends when it is cancelled, so leaving the group does not wait for it.
            defer { group.cancelAll() }
            group.addTask { try await PoolMetadata.fetch(url: url, poolMetadataHash: hash) }
            group.addTask {
                try await Task.sleep(for: limit)
                throw CardanoChainError.operationError("Pool metadata at \(url.text) did not arrive within \(limit)")
            }
            guard let metadata = try await group.next() else { throw CancellationError() }
            return metadata
        }
    }
}
