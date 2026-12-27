import SwiftCardanoCore

public enum CommitteeMemberStatus: Codable, Sendable {
    case active
    case expired
    case unrecognized
}

public struct CommitteeMemberInfo: Codable, CustomStringConvertible, Equatable, Sendable {
    
    public let coldCredential: CommitteeColdCredential
    public let hotCredential: CommitteeHotCredential?
    public let expiration: EpochNumber?
    /// Whether the member's term runs. It says nothing of a resignation: see
    /// ``isResigned``.
    public var status: CommitteeMemberStatus?
    /// Whether the member has resigned, or `nil` when the source does not say.
    /// A member whose term is over, or who never authorized a hot credential,
    /// has not resigned.
    public var isResigned: Bool? = nil
    
    public var description: String {
        return coldCredential.description
    }
}
