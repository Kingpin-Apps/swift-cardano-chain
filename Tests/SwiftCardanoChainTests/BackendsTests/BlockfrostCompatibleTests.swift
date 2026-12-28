import Testing
import Foundation
import HTTPTypes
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

    @Test("Evaluation sends the transaction as hex text, the only form Demeter reads")
    func evaluationBody() async throws {
        let transport = OverridingTransport(routes: [
            Operations.PostUtilsTxsEvaluate.id: .json(
                #"{"result":{"EvaluationResult":{"spend:0":{"memory":1700,"steps":476468}}}}"#)
        ])
        let demeter = try await demeter(transport)
        let cbor = transactionCBOR(redeemers: ["spend:0"])
        let units = try await demeter.evaluateTxCBOR(cbor: cbor)
        #expect(units.count == 1)
        #expect(transport.log.first(Operations.PostUtilsTxsEvaluate.id)?.body == Data(cbor.toHex.utf8))
    }

    @Test("A script that many UTxOs reference is read once")
    func sharedScript() async throws {
        let script = PlutusV3Script(data: Data(hex: "450101002499"))
        let hash = try scriptHash(script: .plutusV3Script(script)).payload.toHex
        let rows = (0..<30).map { index in
            #"{"address":"\#(Self.address)","tx_hash":"\#(String(repeating: "ab", count: 32))","tx_index":\#(index),"output_index":\#(index),"amount":[{"unit":"lovelace","quantity":"1"}],"block":"b","data_hash":null,"inline_datum":null,"reference_script_hash":"\#(hash)"}"#
        }
        let transport = OverridingTransport(routes: [
            Operations.GetAddressesAddressUtxos.id: .json("[" + rows.joined(separator: ",") + "]"),
            Operations.GetScriptsScriptHash.id: .json(#"{"script_hash":"\#(hash)","type":"plutusV3","serialised_size":6}"#),
            Operations.GetScriptsScriptHashCbor.id: .json(#"{"cbor":"450101002499"}"#),
        ])
        let demeter = try await demeter(transport)
        for _ in 0..<2 {
            let utxos = try await demeter.utxos(address: Address(from: .string(Self.address)))
            #expect(utxos.count == 30)
            #expect(utxos.allSatisfy { $0.output.script == .plutusV3Script(script) })
        }
        #expect(transport.log.all.filter { $0.operationID == Operations.GetScriptsScriptHashCbor.id }.count == 1)
    }

    private static let address =
        "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"

    private func demeter(_ transport: OverridingTransport) async throws -> DemeterChainContext {
        try await DemeterChainContext(
            apiKey: "dmtr_fake", network: .preview, environmentVariable: nil,
            client: Client(serverURL: URL(string: try DemeterChainContext.baseURL(for: .preview))!, transport: transport))
    }
}

/// Answers `routes`, and everything else as ``MockTransport`` does.
private struct OverridingTransport: ClientTransport {
    let routes: [String: MockRoute]
    let log = RequestLog()

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        guard routes[operationID] != nil else {
            return try await MockTransport().send(request, body: body, baseURL: baseURL, operationID: operationID)
        }
        return try await MockRouteTransport(routes: routes, log: log)
            .send(request, body: body, baseURL: baseURL, operationID: operationID)
    }
}
