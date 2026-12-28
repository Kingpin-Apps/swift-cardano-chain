import Foundation
import SwiftCardanoCore
import SwiftOgmios

/// `queryLedgerState/utxo` with native reference scripts in the form Ogmios gives them.
///
/// The published schema makes a native script's `json` an object of clauses, where
/// SwiftOgmios declares a `String`: one such script would fail the reading of the whole
/// reply. So the request is made here, and every `json` object is turned into a string of
/// its own text before SwiftOgmios's types read the reply. ``nativeScript(clauses:)``
/// reads that text.
enum OgmiosNativeScripts {
    private static let method = "queryLedgerState/utxo"

    private struct Request: JSONRPCRequest {
        var jsonrpc = JSONRPCVersion
        var method = OgmiosNativeScripts.method
        var params: QueryLedgerStateUtxo.Params
        var id: JSONRPCId?
    }

    private struct Reply: Decodable {
        struct Failure: Decodable {
            var code: Int
            var message: String?
        }
        var method: String?
        var error: Failure?
        var result: [UtxoEntry]?
    }

    /// The entries Ogmios answers `params` with.
    static func utxo(
        _ params: QueryLedgerStateUtxo.Params, from client: OgmiosClient
    ) async throws -> [UtxoEntry] {
        let data = try await client.sendRequestJSON(Request(params: params))
        let reply = try JSONDecoder().decode(Reply.self, from: quotingClauses(in: data))
        if let error = reply.error {
            throw OgmiosError.responseError("Ogmios returned an error: \(error.code) \(error.message ?? "")")
        }
        guard reply.method == method else {
            throw OgmiosError.invalidMethodError(
                "Incorrect method for \(method) response: \(reply.method ?? "nil")")
        }
        return try LedgerValues.required(reply.result, "Ogmios \(method) result")
    }

    // MARK: - Reading the reply

    /// `json` with the object under every `"json"` key written as a string.
    ///
    /// Works on the text, so a script nested deeper than a JSON decoder reads is carried
    /// over like any other. No other member of a UTxO entry is called `json`; asset names
    /// are hex.
    static func quotingClauses(in json: Data) -> Data {
        let quote = UInt8(ascii: "\""), escape = UInt8(ascii: "\\")
        let bytes = [UInt8](json)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)

        /// The index after the string that starts at `start`.
        func endOfString(_ start: Int) -> Int {
            var index = start + 1
            while index < bytes.count {
                if bytes[index] == escape { index += 2; continue }
                if bytes[index] == quote { return index + 1 }
                index += 1
            }
            return bytes.count
        }
        func skipSpace(_ start: Int) -> Int {
            var index = start
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
            return index
        }
        /// The index after the object that starts at `start`, or `nil` when it does not end.
        func endOfObject(_ start: Int) -> Int? {
            var depth = 0
            var index = start
            while index < bytes.count {
                switch bytes[index] {
                case quote:
                    index = endOfString(index)
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                    if depth == 0 { return index + 1 }
                default: break
                }
                index += 1
            }
            return nil
        }

        let key = Array("\"json\"".utf8)
        var index = 0
        while index < bytes.count {
            guard bytes[index] == quote else {
                output.append(bytes[index])
                index += 1
                continue
            }
            let end = endOfString(index)
            output.append(contentsOf: bytes[index..<end])
            let isKey = bytes[index..<end].elementsEqual(key)
            index = end
            guard isKey else { continue }
            let colon = skipSpace(index)
            guard colon < bytes.count, bytes[colon] == UInt8(ascii: ":") else { continue }
            let start = skipSpace(colon + 1)
            guard start < bytes.count, bytes[start] == UInt8(ascii: "{"), let close = endOfObject(start) else { continue }
            output.append(UInt8(ascii: ":"))
            output.append(quote)
            for byte in bytes[start..<close] where byte >= 0x20 {
                if byte == quote || byte == escape { output.append(escape) }
                output.append(byte)
            }
            output.append(quote)
            index = close
        }
        return Data(output)
    }

    // MARK: - Clauses

    /// The deepest nesting of clauses read. Reading takes a call for each level.
    static let maximumDepth = 64

    /// The most members of an `any`, `all` or `some` clause a script can be rebuilt with.
    ///
    /// cardano-ledger writes a longer list with an indefinite length and other tools do
    /// not. The clauses do not say which it was, and the script's hash depends on it.
    static let maximumMembers = 23

    /// The native script `text` gives the clauses of, in the ledger's usual encoding.
    ///
    /// A script's hash covers the bytes it was written in, which the clauses do not keep.
    /// They give the right hash for a script any common tool wrote. Where two usual
    /// encodings exist, this throws.
    static func nativeScript(clauses text: String) throws -> NativeScript {
        // Each level of clauses is an object and an array.
        guard depth(of: text) <= 2 * maximumDepth else {
            throw CardanoChainError.valueError(
                "its clauses nest deeper than \(maximumDepth) levels, and Ogmios sent no cbor")
        }
        let clauses = try ChainJSON.decode(Data(text.utf8), "Ogmios native script")
        return try NativeScript.fromCBOR(data: primitive(clauses).toCBORData())
    }

    private static func depth(of text: String) -> Int {
        var depth = 0, deepest = 0
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                deepest = max(deepest, depth)
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            default: break
            }
        }
        return deepest
    }

    /// `[tag, …]` as the ledger's `native_script` rule has it.
    private static func primitive(_ clause: ChainJSON) throws -> Primitive {
        let what = "Ogmios native script"
        func members() throws -> Primitive {
            let list = try LedgerValues.required(clause["from"]?.array, "\(what) from")
            guard list.count <= maximumMembers else {
                throw CardanoChainError.valueError(
                    "a clause has \(list.count) members and Ogmios sent no cbor, so its hash is not known")
            }
            return .list(try list.map(primitive))
        }
        func slot() throws -> Primitive {
            .uint(try LedgerValues.required(
                LedgerValues.integer(json: clause["slot"], as: UInt64.self, "\(what) slot"), "\(what) slot"))
        }
        switch clause["clause"]?.string {
        case "signature":
            let key = try LedgerValues.hash28(
                hex: LedgerValues.required(clause["from"]?.string, "\(what) from"), "\(what) from")
            return .list([.uint(0), .bytes(key)])
        case "all": return .list([.uint(1), try members()])
        case "any": return .list([.uint(2), try members()])
        case "some":
            // The ledger allows a negative count, which is always met.
            let count = try LedgerValues.required(
                LedgerValues.integer(json: clause["atLeast"], as: Int64.self, "\(what) atLeast"), "\(what) atLeast")
            return .list([.uint(3), count < 0 ? .int(count) : .uint(UInt64(count)), try members()])
        case "after": return .list([.uint(4), try slot()])
        case "before": return .list([.uint(5), try slot()])
        case let other:
            throw CardanoChainError.valueError("\(what) has an unknown clause \(other ?? "nil")")
        }
    }
}
