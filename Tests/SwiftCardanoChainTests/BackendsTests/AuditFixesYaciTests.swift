import Foundation
import OpenAPIRuntime
import SwiftCardanoCore
import SwiftYaciAPI
import Testing

@testable import SwiftCardanoChain

/// Regression tests for the Yaci DevKit findings of the swift-cardano-chain security audit.
@Suite("Audit fixes: Yaci DevKit")
struct AuditFixesYaciTests {

    private func makeContext(
        transport: MockYaciTransport = MockYaciTransport()
    ) throws -> YaciDevkitChainContext {
        try YaciDevkitChainContext(
            apiURL: "http://localhost:8080",
            network: .custom(42),
            client: Client(serverURL: URL(string: "http://localhost:8080")!, transport: transport),
            admin: MockYaciDevkitAdmin()
        )
    }

    private var indexedInput: TransactionInput {
        get throws {
            TransactionInput(
                transactionId: try TransactionId(from: .string(YaciMockData.utxoTxHash)), index: 0)
        }
    }

    // MARK: - utxo(input:) error statuses

    static let failingUtxoStatuses = [500, 503, 401]

    @Test("utxo(input:) throws on a provider error status instead of reporting not found",
          arguments: failingUtxoStatuses)
    func utxoErrorStatusThrows(_ status: Int) async throws {
        let context = try makeContext(transport: MockYaciTransport(failing: ["getUtxo": status]))
        let input = try indexedInput
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: input) }
    }

    @Test("utxo(input:) returns nil only for an explicit 404")
    func utxoNotFound() async throws {
        let context = try makeContext(transport: MockYaciTransport(failing: ["getUtxo": 404]))
        #expect(try await context.utxo(input: try indexedInput) == nil)
    }

    @Test("utxo(input:) still resolves an indexed output")
    func utxoResolves() async throws {
        let context = try makeContext()
        let result = try #require(try await context.utxo(input: try indexedInput))
        #expect(result.0.output.amount.coin == 1_000_000)
    }

    @Test("utxo(input:) throws on a 200 body with no owner address")
    func utxoMissingOwnerThrows() async throws {
        let body = #"{"tx_hash": "\#(YaciMockData.utxoTxHash)", "output_index": 0, "lovelace_amount": 1}"#
        let context = try makeContext(transport: MockYaciTransport(overrides: ["getUtxo": body]))
        let input = try indexedInput
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxo(input: input) }
    }

    // MARK: - stakeAddressInfo account failure

    @Test("stakeAddressInfo throws when the account endpoint fails, instead of reporting unregistered",
          arguments: [500, 404, 401])
    func stakeAccountFailureThrows(_ status: Int) async throws {
        let context = try makeContext(
            transport: MockYaciTransport(failing: ["getStakeAccountDetails": status]))
        let address = try Address(from: .string(YaciMockData.stakeAddress))
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.stakeAddressInfo(address: address)
        }
    }
}
