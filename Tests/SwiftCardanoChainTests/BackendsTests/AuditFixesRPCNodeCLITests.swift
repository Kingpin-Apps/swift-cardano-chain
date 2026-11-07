import BigInt
import Foundation
import SwiftCardanoCore
import Testing
import UTxORPC

@testable import SwiftCardanoChain

/// Regression tests for the audit findings in the UTxO RPC, node-socket and
/// cardano-cli backends.
@Suite("Audit fixes: UTxO RPC, node socket, cardano-cli")
struct AuditFixesRPCNodeCLITests {

    static var address: Address {
        get throws { try Address(from: .string(UTxORPCTests.address)) }
    }

    // MARK: - UTxO RPC SearchUtxos paging

    /// A server that hands back the same next token forever must not keep the
    /// caller paging.
    @Test func aRepeatedSearchTokenThrows() async throws {
        var chain = FakeUTxORPCChain()
        let item = try UTxORPCTests.utxo(0x11, 0, lovelace: 1_000_000)
        chain.searchResponder = { _ in
            .with { $0.items = [item]; $0.nextToken = "again" }
        }
        await #expect(throws: CardanoChainError.self) {
            try await UTxORPCTests.context(chain).utxos(address: try Self.address)
        }
    }

    /// An empty page that still claims more makes no progress.
    @Test func anEmptySearchPageWithATokenThrows() async throws {
        var chain = FakeUTxORPCChain()
        chain.searchResponder = { request in
            let next = (Int(request.startToken) ?? 0) + 1
            return .with { $0.nextToken = String(next) }
        }
        await #expect(throws: CardanoChainError.self) {
            try await UTxORPCTests.context(chain).utxos(address: try Self.address)
        }
    }

    // MARK: - UTxO RPC era summary arithmetic

    /// An era summary whose start epoch has no room for the epochs since
    /// fails cleanly from both callers instead of trapping.
    @Test func anEraStartEpochThatOverflowsThrows() async throws {
        var chain = FakeUTxORPCChain()
        chain.tipSlot = 10 * 432_000
        chain.eraSummaries = [
            .with { $0.name = "conway"; $0.start = .with { $0.slot = 0; $0.epoch = .max } },
        ]
        let context = UTxORPCTests.context(chain, network: .preview)
        await #expect(throws: CardanoChainError.self) { try await context.epoch() }
        await #expect(throws: CardanoChainError.self) { try await context.chainTip() }
    }
}
