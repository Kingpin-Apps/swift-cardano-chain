import Foundation
import SwiftCardanoCore

/// A transaction that does nothing but carry one redeemer for each key, such as `spend:0`.
///
/// An evaluation is only complete for the transaction it was made for, so a test of one has
/// to send a transaction with those redeemers.
func transactionCBOR(redeemers keys: [String]) -> Data {
    let tags = ["spend", "mint", "cert", "reward", "voting", "proposing"]
    let redeemers = keys.map { key in
        let parts = key.split(separator: ":")
        let tag = tags.firstIndex(of: String(parts[0]))!
        return String(format: "84%02x%02x00820000", tag, Int(parts[1])!)
    }
    let body = "a30081825820" + String(repeating: "01", count: 32) + "0001800200"
    let witnesses = "a105" + String(format: "%02x", 0x80 + keys.count) + redeemers.joined()
    return Data(hex: "84" + body + (keys.isEmpty ? "a0" : witnesses) + "f5f6")
}

/// A transaction whose outputs hold native scripts as the bytes given, which the types of
/// SwiftCardanoCore would write their own way.
struct ScriptCarrier {
    let cbor: Data
    let input: TransactionInput
    let address: Address
    let hash: String

    var id: String { input.transactionId.payload.toHex }

    /// - Parameter script: The CBOR of a native script, held by output 0 of 1.2 ada.
    init(script: String, at address: String) throws {
        func bytes(_ hex: String) -> String {
            let count = hex.count / 2
            return (count < 24 ? String(format: "%02x", 0x40 + count)
                : count < 256 ? String(format: "58%02x", count) : String(format: "59%04x", count)) + hex
        }
        self.address = try Address(from: .string(address))
        let output = "a300" + bytes(self.address.toBytes().toHex) + "011a00124f8003d818" + bytes("8200" + script)
        let body = "a30081825820" + String(repeating: "02", count: 32) + "000181" + output + "0200"
        cbor = Data(hex: "84" + body + "a0f5f6")
        input = TransactionInput(transactionId: try Transaction.fromCBOR(data: cbor).transactionBody.id, index: 0)
        hash = try scriptHash(script: .nativeScript(NativeScript.fromCBOR(data: Data(hex: script)))).payload.toHex
    }

    /// Scripts whose hash their JSON does not give: a list of indefinite length, a slot
    /// written longer than it has to be, and one nested deeper than a JSON reader follows.
    static let unusual: [(script: String, json: String)] = [
        ("82019f8200581c" + key + "ff", #"{"type":"all","scripts":[{"type":"sig","keyHash":"\#(key)"}]}"#),
        ("8204190009", #"{"type":"after","slot":9}"#),
        (String(repeating: "820181", count: 128) + "8200581c" + key,
         String(repeating: #"{"type":"all","scripts":["#, count: 128) + #"{"type":"sig","keyHash":"\#(key)"}"#
            + String(repeating: "]}", count: 128)),
    ]
    static let key = String(repeating: "5a", count: 28)
}
