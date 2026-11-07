import BigInt
import Foundation
import SwiftCardanoCore
import Testing

@testable import SwiftCardanoChain

@Suite("LedgerValues helpers for quantities, eras, op-cert counters and submitted ids")
struct LedgerValuesHelpersTests {

    // MARK: outputQuantity

    @Test("Word64 quantities are read exactly", arguments: ["0", "1", "45000000000000000", "18446744073709551615"])
    func outputQuantityInRange(_ text: String) throws {
        #expect(try LedgerValues.outputQuantity(text: text, "quantity") == BigInt(text)!)
    }

    @Test("Quantities outside Word64 or not whole numbers throw", arguments: [
        "-1", "18446744073709551616", "1.5", "", "abc", "1e3",
    ])
    func outputQuantityRejected(_ text: String) {
        #expect(throws: CardanoChainError.self) {
            _ = try LedgerValues.outputQuantity(text: text, "quantity")
        }
    }

    // MARK: era(protocolMajor:)

    @Test("Each protocol major version maps to its era", arguments: [
        (UInt32(0), Era.byron), (1, .byron), (2, .shelley), (3, .allegra), (4, .mary),
        (5, .alonzo), (6, .alonzo), (7, .babbage), (8, .babbage), (9, .conway), (10, .conway), (11, .conway),
    ])
    func eraFromProtocolMajor(major: UInt32, era: Era) {
        #expect(LedgerValues.era(protocolMajor: major) == era)
    }

    // MARK: nextOpCertCount

    @Test("The next op-cert counter is one more")
    func nextOpCertCount() throws {
        #expect(try LedgerValues.nextOpCertCount(after: 0, "counter") == 1)
        #expect(try LedgerValues.nextOpCertCount(after: 41, "counter") == 42)
        #expect(try LedgerValues.nextOpCertCount(after: -1, "counter") == 0)
    }

    @Test("A counter with no successor throws instead of trapping")
    func nextOpCertCountOverflow() {
        #expect(throws: CardanoChainError.self) {
            _ = try LedgerValues.nextOpCertCount(after: Int.max, "counter")
        }
    }

    // MARK: submittedTransactionId

    static func transaction() throws -> (cbor: Data, id: String) {
        let address = try Address(from: .string(
            "addr1q9d34spgg2kdy47n82e7x9pdd6vql6d2engxmpj20jmhuc2047yqd4xnh7u6u5jp4t0q3fkxzckph4tgnzvamlu7k5psuahzcp"))
        let input = TransactionInput(transactionId: TransactionId(payload: Data(repeating: 7, count: 32)), index: 0)
        let tx = Transaction(
            transactionBody: TransactionBody(
                inputs: .list([input]),
                outputs: [TransactionOutput(address: address, amount: Value(coin: 1_000_000))],
                fee: 200_000
            ),
            transactionWitnessSet: TransactionWitnessSet()
        )
        return (try tx.toCBORData(), try #require(tx.id).payload.toHex)
    }

    @Test("A matching echo returns the locally derived id, in any case")
    func submittedIdMatches() throws {
        let (cbor, id) = try Self.transaction()
        #expect(try LedgerValues.submittedTransactionId(echoed: id, cbor: cbor, "submit") == id)
        #expect(try LedgerValues.submittedTransactionId(echoed: id.uppercased(), cbor: cbor, "submit") == id)
    }

    @Test("An echo of another id throws transactionFailed")
    func submittedIdMismatch() throws {
        let (cbor, _) = try Self.transaction()
        let error = #expect(throws: CardanoChainError.self) {
            _ = try LedgerValues.submittedTransactionId(echoed: String(repeating: "ab", count: 32), cbor: cbor, "submit")
        }
        guard case .transactionFailed = error else {
            Issue.record("Expected transactionFailed, got \(String(describing: error))")
            return
        }
    }

    @Test("Bytes that are not a transaction throw invalidArgument")
    func submittedIdNotATransaction() {
        let error = #expect(throws: CardanoChainError.self) {
            _ = try LedgerValues.submittedTransactionId(echoed: "00", cbor: Data([0x01, 0x02]), "submit")
        }
        guard case .invalidArgument = error else {
            Issue.record("Expected invalidArgument, got \(String(describing: error))")
            return
        }
    }
}
