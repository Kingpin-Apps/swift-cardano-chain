import Foundation
import HTTPTypes
import OpenAPIRuntime
import SwiftBlockfrostAPI
import SwiftIagonInsightAPI
import SwiftKoios
import SwiftNexusAPI
import Testing

@testable import SwiftCardanoChain

@Suite("Refused submissions")
struct SubmitRefusalTests {
    static let reason = "BadInputsUTxO"

    /// Refuses every submission, and answers anything else as `fallback` does.
    struct Refusing: ClientTransport {
        var status: Int
        var submit: String
        var fallback: any ClientTransport = MockRouteTransport(routes: [:])

        func send(
            _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
        ) async throws -> (HTTPResponse, HTTPBody?) {
            guard operationID == submit else {
                return try await fallback.send(request, body: body, baseURL: baseURL, operationID: operationID)
            }
            let reply = #"{"status_code":\#(status),"error":"Bad Request","message":"\#(SubmitRefusalTests.reason)"}"#
            return (
                HTTPResponse(status: .init(code: status), headerFields: [.contentType: "application/json"]),
                HTTPBody(reply)
            )
        }
    }

    enum Provider: CaseIterable { case koios, blockfrost, nexus, iagon }

    static func context(_ provider: Provider, status: Int) async throws -> any ChainContext {
        let url = URL(string: "https://example.com")!
        let refusal: [any ClientMiddleware] = [RefusalMiddleware()]
        switch provider {
        case .koios:
            return try await KoiosChainContext(
                network: .preview,
                client: SwiftKoios.Client(
                    serverURL: url,
                    transport: Refusing(
                        status: status, submit: SwiftKoios.Operations.Submittx.id, fallback: KoiosMockTransport()),
                    middlewares: KoiosChainContext.middlewares(apiKey: nil)))
        case .blockfrost:
            return try await BlockFrostChainContext(
                projectId: "fake", network: .preview,
                client: SwiftBlockfrostAPI.Client(
                    serverURL: url,
                    transport: Refusing(
                        status: status, submit: SwiftBlockfrostAPI.Operations.PostTxSubmit.id,
                        fallback: MockTransport()),
                    middlewares: refusal))
        case .nexus:
            return try await NexusChainContext(
                apiKey: "fake", network: .preprod,
                client: SwiftNexusAPI.Client(
                    serverURL: url,
                    transport: Refusing(status: status, submit: SwiftNexusAPI.Operations.SubmitTransaction.id),
                    middlewares: refusal))
        case .iagon:
            return try await IagonInsightChainContext(
                apiKey: "fake", network: .preprod,
                client: SwiftIagonInsightAPI.Client(
                    serverURL: url,
                    transport: Refusing(status: status, submit: SwiftIagonInsightAPI.Operations.PostTxSubmit.id),
                    middlewares: refusal))
        }
    }

    // 400 is in every API document, 418 in none.
    @Test("A refusal is thrown with the provider's reason", arguments: Provider.allCases, [400, 418])
    func reason(provider: Provider, status: Int) async throws {
        let context = try await Self.context(provider, status: status)
        let cbor = try AuditFixesKoiosTests.fixtureTx()
        do {
            _ = try await context.submitTxCBOR(cbor: cbor)
            Issue.record("expected a refusal")
        } catch CardanoChainError.transactionFailed(let message) {
            #expect(message?.contains(Self.reason) == true)
            #expect(message?.contains("Error code: \(status)") == true)
        }
    }
}
