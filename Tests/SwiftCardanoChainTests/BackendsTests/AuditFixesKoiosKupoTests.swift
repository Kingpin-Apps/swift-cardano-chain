import BigInt
import Foundation
import SwiftCardanoCore
import SwiftKoios
import SwiftKupo
import Testing

@testable import SwiftCardanoChain

@Suite("Audit fixes: Kupo")
struct AuditFixesKupoTests {
    static func addressContext(match body: String) -> KupoChainContext {
        KupoTests.context(KupoMockTransport(routes: [
            "/matches/\(KupoTests.address)": .init(flags: ["unspent", "resolve_hashes"], body: "[\(body)]")
        ]))
    }

    @Test("An asset unit with no policy id throws instead of trapping", arguments: ["", "."])
    func assetUnitWithoutPolicy(unit: String) async throws {
        let body = KupoTests.match(index: 0, datumType: nil, datum: nil, scriptHash: nil, script: nil, spent: false)
            .replacingOccurrences(of: #""\#(KupoTests.policy)": 7"#, with: #""\#(unit)": 7"#)
        #expect(body.contains(#""\#(unit)": 7"#))
        let context = Self.addressContext(match: body)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(KupoTests.address)))
        }
    }
}
