#if CLIBACKENDS
import Foundation
import SwiftCardanoCore
import Testing

@testable import SwiftCardanoChain

@Suite("Reference scripts as cardano-cli prints them")
struct CardanoCLIReferenceScriptTests {
    private static func script(_ json: String) throws -> ScriptType {
        try CardanoCliChainContext.getScript(
            from: ChainJSON.decode(Data(#"{"script":\#(json),"scriptLanguage":""}"#.utf8), "reference script"))
    }

    /// A tiny Plutus program, wrapped once, the form its hash is taken over.
    static let plutusHex = "450101002499"

    @Test("A Plutus reference script is the same however many times cardano-cli wraps it", arguments: [
        plutusHex, "46" + plutusHex,
    ])
    func plutusReferenceScript(_ hex: String) throws {
        let bytes = Data(hex: Self.plutusHex)
        let expected: [(String, ScriptType)] = [
            ("PlutusScriptV1", .plutusV1Script(PlutusV1Script(data: bytes))),
            ("PlutusScriptV2", .plutusV2Script(PlutusV2Script(data: bytes))),
            ("PlutusScriptV3", .plutusV3Script(PlutusV3Script(data: bytes))),
        ]
        for (type, script) in expected {
            #expect(try Self.script(#"{"type":"\#(type)","description":"","cborHex":"\#(hex)"}"#) == script)
        }
    }

    /// Scripts the ledger accepts whose byte string has more behind it or a long length.
    @Test("A Plutus script in an unusual encoding keeps its bytes, wrapped or not", arguments: [
        ("PlutusScriptV1", "45010000249900"), ("PlutusScriptV2", "45010000249900"),
        ("PlutusScriptV2", "5b00000000000000050100002499"), ("PlutusScriptV3", "5b00000000000000050101002499"),
        ("PlutusScriptV2", "58050100002499"),
    ])
    func unusualPlutusScript(_ type: String, _ hex: String) throws {
        let bytes = Data(hex: hex)
        let expected: ScriptType = switch type {
        case "PlutusScriptV1": .plutusV1Script(PlutusV1Script(data: bytes))
        case "PlutusScriptV2": .plutusV2Script(PlutusV2Script(data: bytes))
        default: .plutusV3Script(PlutusV3Script(data: bytes))
        }
        for printed in [hex, String(format: "%02x", 0x40 + bytes.count) + hex] {
            #expect(try Self.script(#"{"type":"\#(type)","description":"","cborHex":"\#(printed)"}"#) == expected)
        }
    }

    @Test("A native reference script is read from cborHex or from its clauses")
    func nativeReferenceScript() throws {
        let key = VerificationKeyHash(payload: Data(repeating: 7, count: 28))
        let native = ScriptType.nativeScript(.scriptPubkey(ScriptPubkey(keyHash: key)))
        let hex = "8200581c" + key.payload.toHex
        for json in [
            #"{"type":"SimpleScript","description":"","cborHex":"\#(hex)"}"#,
            #"{"type":"sig","keyHash":"\#(key.payload.toHex)"}"#,
        ] {
            #expect(try scriptHash(script: Self.script(json)) == scriptHash(script: native))
        }
    }

    @Test("A reference script of an unknown type, or without its bytes, throws", arguments: [
        #"{"type":"PlutusScriptV9","description":"","cborHex":"450101002499"}"#,
        #"{"type":"SimpleScript","description":""}"#,
        #"{"type":"PlutusScriptV3","description":""}"#,
    ])
    func badReferenceScript(_ json: String) {
        #expect(throws: CardanoChainError.self) { _ = try Self.script(json) }
    }
}
#endif
