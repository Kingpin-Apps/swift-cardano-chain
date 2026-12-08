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

    @Test("A missing key throws before any request")
    func missingKey() async {
        await #expect(throws: CardanoChainError.self) {
            _ = try await DemeterChainContext(apiKey: nil, network: .preview, environmentVariable: nil)
        }
    }

    @Test("Demeter reports its provider and forwards queries")
    func forwarding() async throws {
        let demeter = try await DemeterChainContext(
            apiKey: "dmtr_fake", network: .preview, environmentVariable: nil,
            client: mockClient("https://cardano-preview.blockfrost-m1.dmtr.host/api/v0"))

        #expect(demeter.name == "Demeter")
        #expect(demeter.type == .online)
        #expect(demeter.networkId == .testnet)
        #expect(try await demeter.lastBlockSlot() == 1000)
    }
}
