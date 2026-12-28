import Foundation

/// Thrown by a list query when some of the list's items cannot be read.
///
/// Anyone can send an output to an address, or submit a governance action, so one
/// unusual item must not hide the others. It must not go missing without notice
/// either, so the query throws this error, which holds the items that were read
/// and names those that were not:
///
/// ```swift
/// do {
///     utxos = try await context.utxos(address: address)
/// } catch let error as IncompleteListError<UTxO> {
///     utxos = error.readable        // every other output of the address
///     print(error.unreadable)       // the outputs left out, and why
/// }
/// ```
///
/// ``ChainContext/utxos(address:)`` throws it as `IncompleteListError<UTxO>` when a
/// reference script cannot be read, and ``ChainContext/govActionsAll()`` as
/// `IncompleteListError<GovActionVotes>` when a proposal cannot.
public struct IncompleteListError<Element: Sendable>: Error, Sendable, CustomStringConvertible, LocalizedError {
    /// The list that was asked for.
    public let list: String
    /// The items that were read, complete and in the list's order.
    public let readable: [Element]
    /// The items that were not.
    public let unreadable: [UnreadableItem]

    public init(list: String, readable: [Element], unreadable: [UnreadableItem]) {
        self.list = list
        self.readable = readable
        self.unreadable = unreadable
    }

    public var description: String {
        "\(list): \(unreadable.count) of \(readable.count + unreadable.count) could not be read: "
            + unreadable.map(\.description).joined(separator: "; ")
    }

    public var errorDescription: String? { description }
}

/// An item an ``IncompleteListError`` leaves out.
public struct UnreadableItem: Sendable, Hashable, CustomStringConvertible {
    /// The item, as `<transaction id>#<index>`: an output, or a governance action.
    public let id: String
    /// Why it could not be read.
    public let reason: String

    public init(id: String, reason: String) {
        self.id = id
        self.reason = reason
    }

    public var description: String { "\(id): \(reason)" }
}
