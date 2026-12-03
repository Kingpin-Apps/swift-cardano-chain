import Testing
import Foundation
import OpenAPIRuntime
import SwiftCardanoCore
import SwiftBlockfrostAPI
@testable import SwiftCardanoChain

@Suite("Blockfrost-compatible provider contexts")
struct BlockfrostCompatibleTests {
    private func mockClient(_ url: String) -> Client {
        Client(serverURL: URL(string: url)!, transport: MockTransport())
    }

    @Test("Demeter base URLs")
    func demeterURLs() throws {
        #expect(try DemeterChainContext.baseURL(for: .mainnet) == "https://cardano-mainnet.blockfrost-m1.dmtr.host/api/v0")
        #expect(try DemeterChainContext.baseURL(for: .preprod) == "https://cardano-preprod.blockfrost-m1.dmtr.host/api/v0")
        #expect(try DemeterChainContext.baseURL(for: .preview) == "https://cardano-preview.blockfrost-m1.dmtr.host/api/v0")
    }

    @Test("Iagon Insight base URLs, and no preview")
    func iagonURLs() async throws {
        #expect(try IagonInsightChainContext.baseURL(for: .mainnet) == "https://mainnet.insight.iagon.com/api/v0")
        #expect(try IagonInsightChainContext.baseURL(for: .preprod) == "https://preprod.insight.iagon.com/api/v0")
        await #expect(throws: CardanoChainError.self) {
            _ = try await IagonInsightChainContext(apiKey: "iagi_fake", network: .preview)
        }
    }

    @Test("A missing key throws before any request")
    func missingKey() async {
        await #expect(throws: CardanoChainError.self) {
            _ = try await DemeterChainContext(apiKey: nil, network: .preview, environmentVariable: nil)
        }
        await #expect(throws: CardanoChainError.self) {
            _ = try await NexusChainContext(apiKey: "", network: .preview, environmentVariable: nil)
        }
    }

    @Test("Named contexts report their provider and forward queries")
    func forwarding() async throws {
        let demeter = try await DemeterChainContext(
            apiKey: "dmtr_fake", network: .preview, environmentVariable: nil,
            client: mockClient("https://cardano-preview.blockfrost-m1.dmtr.host/api/v0"))
        let iagon = try await IagonInsightChainContext(
            apiKey: "iagi_fake", network: .preprod, environmentVariable: nil,
            client: mockClient("https://preprod.insight.iagon.com/api/v0"))
        let nexus = try await NexusChainContext(
            apiKey: "nxs_fake", network: .preview, environmentVariable: nil,
            client: mockClient("https://nexus.gerowallet.io/api/v0"))

        #expect(demeter.name == "Demeter")
        #expect(iagon.name == "Iagon Insight")
        #expect(nexus.name == "Nexus")
        #expect(demeter.type == .online)
        #expect(iagon.networkId == .testnet)
        #expect(try await demeter.lastBlockSlot() == 1000)
        #expect(try await nexus.lastBlockSlot() == 1000)
    }

    @Test("Nexus reads stake accounts from its own API with X-Api-Key")
    func nexusStakeAddressInfo() async throws {
        let stake = "stake_test1upyz3gk6mw5he20apnwfn96cn9rscgvmmsxc9r86dh0k66gswf59n"
        let seen = RequestBox()
        let body = """
        {"active":true,"registered":true,"activeEpoch":412,"stakeAddress":"\(stake)",
         "withdrawableAmount":"1234567","poolId":"pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy",
         "drepId":"drep1kqhhkv66a0egfw7uyz7u8dv7fcvr4ck0c3ad9k9urx3yzhefup0"}
        """
        let nexus = try await NexusChainContext(
            apiKey: "nxs_fake", network: .preview, environmentVariable: nil,
            client: mockClient("https://nexus.gerowallet.io/api/v0"),
            fetch: { request in
                await seen.set(request)
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), response)
            })

        let info = try await nexus.stakeAddressInfo(address: try Address(from: .string(stake)))
        let request = await seen.request
        #expect(request?.url?.absoluteString == "https://nexus.gerowallet.io/api/account/\(stake)/info")
        #expect(request?.value(forHTTPHeaderField: "X-Api-Key") == "nxs_fake")
        #expect(info.count == 1)
        #expect(info[0].address == stake)
        #expect(info[0].active == true)
        #expect(info[0].rewardAccountBalance == 1_234_567)
        #expect(info[0].stakeDelegation != nil)
        #expect(info[0].voteDelegation != nil)
    }

    @Test("Nexus account errors carry the HTTP status")
    func nexusStakeAddressError() async throws {
        let nexus = try await NexusChainContext(
            apiKey: "nxs_fake", network: .preview, environmentVariable: nil,
            client: mockClient("https://nexus.gerowallet.io/api/v0"),
            fetch: { request in
                (Data(#"{"error":"Stake account information not found"}"#.utf8),
                 HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            })
        await #expect(throws: CardanoChainError.self) {
            _ = try await nexus.stakeAddressInfo(
                address: try Address(from: .string("stake_test1upyz3gk6mw5he20apnwfn96cn9rscgvmmsxc9r86dh0k66gswf59n")))
        }
    }
}

private actor RequestBox {
    var request: URLRequest?
    func set(_ request: URLRequest) { self.request = request }
}
