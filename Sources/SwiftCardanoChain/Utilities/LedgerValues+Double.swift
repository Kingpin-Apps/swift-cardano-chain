import Foundation
import SwiftCardanoCore

extension LedgerValues {
    /// The exact decimal a provider sent, from the `Double` a generated client
    /// decoded it into.
    ///
    /// JSON numbers such as `0.0000721` reach a generated client as `Double`.
    /// Swift prints a `Double` as the shortest text that reads back as the same
    /// value, which for a ledger ratio sent as short decimal text is that text,
    /// so the decimal is exact where a binary fraction would not be.
    static func decimal(_ value: Double, _ what: @autoclosure () -> String) throws -> Decimal {
        guard value.isFinite,
              let decimal = Decimal(string: value.description, locale: Locale(identifier: "en_US_POSIX"))
        else {
            throw CardanoChainError.valueError("\(what()): \(value) is not a decimal")
        }
        return decimal
    }

    static func unitInterval(double value: Double?, _ what: @autoclosure () -> String) throws -> UnitInterval {
        let what = what()
        return try unitInterval(decimal(required(value, what), what), what)
    }

    static func nonNegativeInterval(double value: Double?, _ what: @autoclosure () -> String) throws -> NonNegativeInterval {
        let what = what()
        return try nonNegativeInterval(decimal(required(value, what), what), what)
    }
}
