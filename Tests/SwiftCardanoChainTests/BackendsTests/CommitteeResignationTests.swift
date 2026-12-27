import Foundation
import SwiftCardanoCore
import SwiftKoios
import Testing

@testable import SwiftCardanoChain

#if NODESOCKET
import SwiftCardanoNetwork
#endif

/// A committee member who has resigned is not one whose term is over, or who
/// never authorized a hot credential.
@Suite("Committee resignations")
struct CommitteeResignationTests {
    private static let cold = String(repeating: "ab", count: 28)
    private static let hot = String(repeating: "cd", count: 28)

    private func koios(status: String?, hot: String?, expiration: Int) async throws -> CommitteeMemberInfo {
        let status = status.map { "\"\($0)\"" } ?? "null"
        let hotFields = hot.map { #""cc_hot_hex": "\#($0)", "cc_hot_has_script": false,"# } ?? ""
        let context = try await KoiosChainContext(
            network: .preview,
            client: SwiftKoios.Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport(overrides: [
                    "committee_info": #"""
                    {"proposal_id": null, "quorum_numerator": 1, "quorum_denominator": 2, "members": [
                      {"status": \#(status), \#(hotFields) "cc_cold_hex": "\#(Self.cold)",
                       "cc_cold_has_script": false, "expiration_epoch": \#(expiration)}]}
                    """#
                ])
            )
        )
        let credential = CommitteeColdCredential(
            credential: .verificationKeyHash(try VerificationKeyHash(from: .string(Self.cold))))
        let info = try await context.committeeMemberInfo(cold: credential)
        #expect(try await context.committeeState().members.first?.isResigned == info.isResigned)
        return info
    }

    @Test("Koios: only a resigned member has resigned")
    func koiosStates() async throws {
        let authorized = try await koios(status: "authorized", hot: Self.hot, expiration: 100_000)
        #expect(authorized.isResigned == false && authorized.hotCredential != nil && authorized.status == .active)
        let over = try await koios(status: "authorized", hot: Self.hot, expiration: 1)
        #expect(over.isResigned == false && over.status == .expired)
        let never = try await koios(status: "not_authorized", hot: nil, expiration: 100_000)
        #expect(never.isResigned == false && never.hotCredential == nil)
        let resigned = try await koios(status: "resigned", hot: nil, expiration: 100_000)
        #expect(resigned.isResigned == true && resigned.hotCredential == nil)
        #expect(try await koios(status: nil, hot: nil, expiration: 100_000).isResigned == nil)
    }

    @Test("A stored member without the field is of unknown resignation")
    func olderJSON() throws {
        let info = CommitteeMemberInfo(
            coldCredential: CommitteeColdCredential(
                credential: .verificationKeyHash(try VerificationKeyHash(from: .string(Self.cold)))),
            hotCredential: nil, expiration: 5, status: .expired)
        #expect(info.isResigned == nil)
        let json = try JSONEncoder().encode(info)
        #expect(!String(decoding: json, as: UTF8.self).contains("isResigned"))
        #expect(try JSONDecoder().decode(CommitteeMemberInfo.self, from: json) == info)
    }

    #if CLIBACKENDS
    @Test("cardano-cli: the authorization's tag tells a resignation")
    func cliStates() {
        func resigned(_ tag: String) -> Bool? {
            CardanoCliChainContext.hasResigned(["hotCredsAuthStatus": ["tag": .init(stringLiteral: tag)]])
        }
        #expect(resigned("MemberResigned") == true)
        #expect(resigned("MemberAuthorized") == false)
        #expect(resigned("MemberNotAuthorized") == false)
        #expect(CardanoCliChainContext.hasResigned([:]) == nil)
    }
    #endif

    #if NODESOCKET
    @Test("Node: vote delegations are matched by kind and hash")
    func nodeVoteDelegation() throws {
        let hash = try VerificationKeyHash(from: .string(Self.cold))
        let key = StakeCredential(credential: .verificationKeyHash(hash))
        let script = StakeCredential(credential: .scriptHash(ScriptHash(payload: hash.payload)))
        let delegatees = VoteDelegatees(entries: [
            VoteDelegateeEntry(credential: script, drep: DRep(credential: .alwaysAbstain)),
        ])
        #expect(NodeSocketChainContext.voteDelegation(of: script, in: delegatees)?.credential == .alwaysAbstain)
        #expect(NodeSocketChainContext.voteDelegation(of: key, in: delegatees) == nil)
        #expect(!NodeSocketChainContext.hasResigned(.notAuthorised))
        #expect(NodeSocketChainContext.hasResigned(.resigned(CommitteeHotCredential(
            credential: .verificationKeyHash(hash)))))
    }
    #endif
}
