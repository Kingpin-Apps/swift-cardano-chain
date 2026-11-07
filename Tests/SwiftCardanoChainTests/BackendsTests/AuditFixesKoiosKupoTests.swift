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

    // MARK: Datum and native script binding

    @Test("The fixture datum hashes to the hash it is served under")
    func fixtureDatumMatchesHash() throws {
        let bytes = try #require(Data(hexString: "d87980"))
        #expect(try KupoChainContext.checkedDatum(bytes, hash: KupoTests.datumHash) == bytes)
    }

    @Test("An inline datum that does not hash to its listed hash is refused")
    func mismatchedInlineDatum() async throws {
        let body = KupoTests.match(index: 0, datumType: "inline", datum: "d87a80", scriptHash: nil, script: nil, spent: false)
        let context = Self.addressContext(match: body)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(KupoTests.address)))
        }
    }

    @Test("A fetched inline datum that does not hash to its listed hash is refused")
    func mismatchedFetchedDatum() async throws {
        let transport = KupoMockTransport(routes: [
            "/matches/\(KupoTests.address)": .init(
                flags: ["unspent", "resolve_hashes"],
                body: "[" + KupoTests.match(
                    index: 0, datumType: "inline", datum: nil, scriptHash: nil, script: nil, spent: false) + "]"),
            "/datums/\(KupoTests.datumHash)": .init(body: #"{"datum": "d87a80"}"#),
        ])
        let context = KupoTests.context(transport)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(KupoTests.address)))
        }
        #expect(transport.paths.contains("/datums/\(KupoTests.datumHash)"))
    }

    @Test("datumCBOR(hash:) and datum(hash:) refuse bytes that do not hash to the requested hash")
    func mismatchedDatumByHash() async throws {
        let context = KupoTests.context(KupoMockTransport(routes: [
            "/datums/\(KupoTests.datumHash)": .init(body: #"{"datum": "d87a80"}"#)
        ]))
        let hash = try DatumHash(payload: Data(hex: KupoTests.datumHash))
        await #expect(throws: CardanoChainError.self) { _ = try await context.datumCBOR(hash: hash) }
        await #expect(throws: CardanoChainError.self) { _ = try await context.datum(hash: hash) }
    }

    @Test("A native script that does not hash to its listed hash is refused")
    func mismatchedNativeScript() async throws {
        let script = Components.Schemas.Script(language: .native, script: KupoTests.nativeHex)
        #expect(throws: CardanoChainError.self) {
            _ = try KupoChainContext.scriptType(script, hash: String(repeating: "00", count: 28))
        }
        _ = try KupoChainContext.scriptType(script, hash: try KupoTests.nativeHash())

        let body = KupoTests.match(
            index: 0, datumType: nil, datum: nil, scriptHash: String(repeating: "00", count: 28),
            script: #"{"language": "native", "script": "\#(KupoTests.nativeHex)"}"#, spent: false)
        let context = Self.addressContext(match: body)
        await #expect(throws: CardanoChainError.self) {
            _ = try await context.utxos(address: try Address(from: .string(KupoTests.address)))
        }
    }
}
