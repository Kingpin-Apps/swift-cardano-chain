import Foundation
import HTTPTypes
import OpenAPIRuntime
import SwiftCardanoCore
import SwiftKoios
import Testing

@testable import SwiftCardanoChain

/// A Koios server that, like the real one, sends at most 1,000 rows and says nothing of the rest.
private struct PagedKoiosTransport: ClientTransport {
    static let address = "addr_test1vr2p8st5t5cxqglyjky7vk98k7jtfhdpvhl4e97cezuhn0cqcexl7"

    let utxoCount: Int
    let poolIDs: [String]
    let log = RequestLog()

    static func hash(_ row: Int) -> String { String(format: "%064x", row / 3) }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let seen = SeenRequest(operationID: operationID, request: request, body: nil, baseURL: baseURL)
        log.append(seen)
        let limit = min(seen.query("limit").flatMap { Int($0) } ?? 1000, 1000)
        // Koios orders only by columns the request selects.
        if let order = seen.query("order"), let select = seen.query("select")?.split(separator: ",") {
            for column in order.split(separator: ",") where !select.contains(column.split(separator: ".")[0]) {
                return (HTTPResponse(status: .badRequest), nil)
            }
        }
        let rows: [String]
        switch operationID {
        case "address_utxos":
            // Outputs come three to a transaction, so a page ends inside one.
            var start = 0
            if let after = seen.query("or") {
                start = try #require((0..<utxoCount).first { row in
                    after == "(tx_hash.gt.\(Self.hash(row)),and(tx_hash.eq.\(Self.hash(row)),tx_index.gt.\(row % 3)))"
                }) + 1
            }
            rows = (start..<utxoCount).prefix(limit).map {
                #"{"tx_hash":"\#(Self.hash($0))","tx_index":\#($0 % 3),"address":"\#(Self.address)","value":"\#($0 + 1)","is_spent":false}"#
            }
        case "pool_list":
            guard seen.query("select") == "pool_id_bech32,pool_status" else {
                return (HTTPResponse(status: .badRequest), nil)
            }
            let start = seen.query("offset").flatMap { Int($0) } ?? 0
            rows = poolIDs.enumerated().dropFirst(start).prefix(limit).map { index, id in
                let status = ["registered", "retiring", "retired"][index % 3]
                return #"{"pool_id_bech32":"\#(id)","pool_status":"\#(status)"}"#
            }
        default:
            return try await KoiosMockTransport().send(
                request, body: body, baseURL: baseURL, operationID: operationID)
        }
        return (
            HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]),
            HTTPBody("[" + rows.joined(separator: ",") + "]")
        )
    }
}

@Suite("Koios lists longer than one page")
struct KoiosPagingTests {
    private func context(
        utxos: Int = 0, pools: [String] = [], middlewares: [any ClientMiddleware] = [KoiosPagingMiddleware()]
    ) async throws -> (KoiosChainContext, RequestLog) {
        let transport = PagedKoiosTransport(utxoCount: utxos, poolIDs: pools)
        let client = Client(
            serverURL: URL(string: "https://preprod.koios.rest/api/v1")!, transport: transport, middlewares: middlewares)
        return (try await KoiosChainContext(network: .preprod, client: client), transport.log)
    }

    private var address: Address { get throws { try Address(from: .string(PagedKoiosTransport.address)) } }

    @Test("Every UTxO of an address is read, once", arguments: [(0, 1), (999, 1), (1000, 2), (2500, 3)])
    func utxos(_ count: Int, _ requests: Int) async throws {
        let (context, log) = try await context(utxos: count)
        let utxos = try await context.utxos(address: address)
        #expect(utxos.map { Int($0.output.amount.coin) } == Array(1..<(count + 1)))
        #expect(Set(utxos.map(\.input)).count == count)
        let seen = log.all.filter { $0.operationID == "address_utxos" }
        #expect(seen.count == requests)
        #expect(seen.allSatisfy { $0.query("order") == "tx_hash,tx_index" && $0.query("limit") == "1000" })
    }

    @Test("A client without the paging middleware throws on a full page, not a partial list")
    func noMiddleware() async throws {
        let (short, _) = try await context(utxos: 999, middlewares: [])
        #expect(try await short.utxos(address: address).count == 999)
        let (full, _) = try await context(utxos: 1500, middlewares: [])
        await #expect(throws: CardanoChainError.self) { _ = try await full.utxos(address: address) }
    }

    @Test("A list past the most pages throws")
    func tooLong() async throws {
        let (context, _) = try await context(utxos: 2500)
        await context.setMaxPages(2)
        await #expect(throws: CardanoChainError.self) { _ = try await context.utxos(address: address) }
    }

    @Test("Stake pools past the first page are read, and retired ones left out")
    func stakePools() async throws {
        let pools = try (0..<2100).map { row in
            try PoolOperator(poolKeyHash: PoolKeyHash(payload: Data(hex: String(format: "%056x", row)))).id()
        }
        let (context, log) = try await context(pools: pools)
        let found = try await context.stakePools().map { try $0.id() }
        #expect(found == pools.enumerated().filter { $0.offset % 3 != 2 }.map(\.element))
        #expect(log.all.filter { $0.operationID == "pool_list" }.map { $0.query("offset") } == [nil, "1000", "2000"])
    }

    @Test("The governance lists ask for an order Koios accepts")
    func governanceOrder() async throws {
        let (context, log) = try await context()
        _ = try await context.openGovActions()
        _ = try await context.govActionsAll()
        #expect(log.all.filter { $0.operationID == "proposal_list" }.count == 2)
        #expect(log.first("proposal_votes")?.query("order") == "block_time.desc,voter_id")
    }
}
