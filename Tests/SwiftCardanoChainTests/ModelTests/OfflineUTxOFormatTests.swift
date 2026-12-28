import BigInt
import Foundation
import SwiftCardanoCore
import SystemPackage
import Testing

@testable import SwiftCardanoChain

@Suite("UTxOs in an offline transfer file")
struct OfflineUTxOFormatTests {
    private static let address =
        "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"
    private static let txId = String(repeating: "39", count: 32)
    /// A UTxO as files held it before they held CBOR: JSON text of its fields.
    private static let oldUTxO = #"{"input":{"index":0,"transactionId":"\#(txId)"},"output":{"address":"\#(address)","amount":5000000,"datum":{"_TYPE":1,"datum":{"data":{"constructor":0,"fields":[{"int":42},{"bytes":"abcdef"}]}}},"postAlonzo":false}}"#

    private func utxo(
        datum: String? = nil, datumHash: DatumHash? = nil, script: ScriptType? = nil, amount: Value = Value(coin: 5_000_000)
    ) throws -> UTxO {
        UTxO(
            input: TransactionInput(transactionId: try TransactionId(from: .string(Self.txId)), index: 7),
            output: SwiftCardanoCore.TransactionOutput(
                address: try Address(from: .string(Self.address)), amount: amount, datumHash: datumHash,
                datumOption: try datum.map { try LedgerValues.inlineDatum(Data(hex: $0), "test") }, script: script))
    }

    /// `utxos` saved to a file and loaded again, the text of the file changed by `edit`.
    private func reloaded(_ utxos: [UTxO], edit: (String) -> String = { $0 }) throws -> [UTxO] {
        let path = FilePath(NSTemporaryDirectory()).appending("offline-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(atPath: path.string) }
        var transfer = OfflineTransfer()
        transfer.addresses = [try AddressInfo(
            address: Address(from: .string(Self.address)), date: Date(timeIntervalSince1970: 0), used: true, utxos: utxos)]
        try transfer.save(to: path)
        let text = try String(contentsOfFile: path.string, encoding: .utf8)
        try edit(text).write(toFile: path.string, atomically: true, encoding: .utf8)
        return try #require(try OfflineTransfer.load(from: path).addresses.first).utxos
    }

    /// The text of a file with `old` in place of the one UTxO that `utxo` was saved as.
    private func replacing(_ utxo: UTxO, with old: String) throws -> [UTxO] {
        let hex = try utxo.toCBORHex()
        let literal = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        return try reloaded([utxo]) { text in
            #expect(text.contains("\"\(hex)\""))
            return text.replacingOccurrences(of: "\"\(hex)\"", with: literal)
        }
    }

    @Test("An inline datum keeps its bytes and hash, however it was written", arguments: InlineDatumBytesTests.datums + [
        "d87982182a43abcdef",  // a constructor with a fixed-length field list
        "d8799f9f0102ffff",  // an indefinite list in a constructor
        "9f0102ff", "bf014101ff", "d8799fff", "d8668218c88101",
        String(repeating: "81", count: 100) + "01",  // deeper than JSON on a small stack
        String(repeating: "81", count: 5000) + "01",  // deeper than JSON at all
    ])
    func datumBytes(_ datum: String) throws {
        let saved = try utxo(datum: datum)
        let loaded = try #require(try reloaded([saved]).first)
        #expect(loaded.output.datumOption?.datumCBOR?.toHex == datum)
        #expect(try loaded.output.datumOption?.inlineDatumHash() == saved.output.datumOption?.inlineDatumHash())
        #expect(try loaded.toCBORHex() == saved.toCBORHex())
    }

    @Test("Every other part of a UTxO survives, in order")
    func otherParts() throws {
        let policy = ScriptHash(payload: Data(repeating: 0xcd, count: 28))
        let amount = Value(
            coin: BigInt(UInt64.max),
            multiAsset: MultiAsset([policy: Asset([try AssetName(payload: Data([1, 2])): BigInt(UInt64.max)])]))
        let native = try NativeScript.fromCBOR(data: Data(hex: "82051809"))
        let utxos = [
            try utxo(amount: amount),
            try utxo(datumHash: DatumHash(payload: Data(repeating: 9, count: 32))),
            try utxo(script: .nativeScript(native)),
            try utxo(datum: "1801", script: .plutusV3Script(PlutusV3Script(data: Data(hex: "46010000222499")))),
        ]
        let loaded = try reloaded(utxos)
        #expect(loaded.map(\.input) == utxos.map(\.input))
        #expect(loaded.map(\.output.address) == utxos.map(\.output.address))
        #expect(loaded.map(\.output.amount) == utxos.map(\.output.amount))
        #expect(loaded.map(\.output.datumHash) == utxos.map(\.output.datumHash))
        #expect(loaded.map(\.output.datumOption) == utxos.map(\.output.datumOption))
        for (one, other) in zip(loaded, utxos) {
            #expect(try one.output.script.map { try scriptHash(script: $0) } == other.output.script.map { try scriptHash(script: $0) })
        }
        #expect(try reloaded([]).isEmpty)
    }

    @Test("A file written before UTxOs were stored as CBOR is still read")
    func oldFile() throws {
        let loaded = try #require(try replacing(utxo(), with: Self.oldUTxO).first)
        #expect(loaded.input.index == 0)
        #expect(loaded.input.transactionId.payload.toHex == Self.txId)
        #expect(try loaded.output.address.toBech32() == Self.address)
        #expect(loaded.output.amount.coin == 5_000_000)
        #expect(try loaded.output.datumOption?.datum == .data(PlutusData.fromCBOR(data: Data(hex: "d8799f182a43abcdefff"))))
        // Saved again, it is in the new form.
        let again = try reloaded([loaded]) { text in
            #expect(!text.contains("transactionId"))
            return text
        }
        #expect(again.first?.output.datumOption == loaded.output.datumOption)
        // As JSON may be written by hand.
        #expect(try replacing(utxo(), with: "\n  " + Self.oldUTxO).count == 1)
    }

    @Test("Text that is no UTxO is refused", arguments: ["", "zz", "8258", "{}", "null", "80", "[]"])
    func notAUTxO(_ text: String) throws {
        #expect(throws: (any Error).self) { try replacing(utxo(), with: text) }
    }
}
