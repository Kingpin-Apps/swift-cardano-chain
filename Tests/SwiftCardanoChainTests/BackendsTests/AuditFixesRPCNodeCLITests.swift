import BigInt
import Foundation
import SwiftCardanoCore
import Testing
import UTxORPC

#if CLIBACKENDS && canImport(Darwin)
import Command
import Mockable
import SwiftCardanoUtils
import SystemPackage
#endif

@testable import SwiftCardanoChain

/// Regression tests for the audit findings in the UTxO RPC, node-socket and
/// cardano-cli backends.
@Suite("Audit fixes: UTxO RPC, node socket, cardano-cli")
struct AuditFixesRPCNodeCLITests {

    static var address: Address {
        get throws { try Address(from: .string(UTxORPCTests.address)) }
    }

    // MARK: - UTxO RPC SearchUtxos paging

    /// A server that hands back the same next token forever must not keep the
    /// caller paging.
    @Test func aRepeatedSearchTokenThrows() async throws {
        var chain = FakeUTxORPCChain()
        let item = try UTxORPCTests.utxo(0x11, 0, lovelace: 1_000_000)
        chain.searchResponder = { _ in
            .with { $0.items = [item]; $0.nextToken = "again" }
        }
        await #expect(throws: CardanoChainError.self) {
            try await UTxORPCTests.context(chain).utxos(address: try Self.address)
        }
    }

    /// An empty page that still claims more makes no progress.
    @Test func anEmptySearchPageWithATokenThrows() async throws {
        var chain = FakeUTxORPCChain()
        chain.searchResponder = { request in
            let next = (Int(request.startToken) ?? 0) + 1
            return .with { $0.nextToken = String(next) }
        }
        await #expect(throws: CardanoChainError.self) {
            try await UTxORPCTests.context(chain).utxos(address: try Self.address)
        }
    }

    // MARK: - UTxO RPC era summary arithmetic

    /// An era summary whose start epoch has no room for the epochs since
    /// fails cleanly from both callers instead of trapping.
    @Test func anEraStartEpochThatOverflowsThrows() async throws {
        var chain = FakeUTxORPCChain()
        chain.tipSlot = 10 * 432_000
        chain.eraSummaries = [
            .with { $0.name = "conway"; $0.start = .with { $0.slot = 0; $0.epoch = .max } },
        ]
        let context = UTxORPCTests.context(chain, network: .preview)
        await #expect(throws: CardanoChainError.self) { try await context.epoch() }
        await #expect(throws: CardanoChainError.self) { try await context.chainTip() }
    }

    // MARK: - utxo(input:) answers only for the input asked for

    static func input(_ txByte: UInt8, _ index: UInt16) -> TransactionInput {
        TransactionInput(transactionId: TransactionId(payload: Data(repeating: txByte, count: 32)), index: index)
    }

    /// A server that answers ReadUtxos with some other output is not taken
    /// at its word; the wrapped context is asked instead.
    @Test func aUTxORPCReplyForAnotherInputIsIgnored() async throws {
        var chain = FakeUTxORPCChain()
        chain.utxos = [try UTxORPCTests.utxo(0x22, 0, lovelace: 9_000_000)]
        chain.readUtxosIgnoresKeys = true
        #expect(try await UTxORPCTests.context(chain).utxo(input: Self.input(0x11, 0)) == nil)

        var wrappedChain = FakeUTxORPCChain()
        wrappedChain.utxos = [try UTxORPCTests.utxo(0x11, 0, lovelace: 5_000_000)]
        let context = UTxORPCTests.context(chain, wrapping: UTxORPCTests.context(wrappedChain))
        let found = try await context.utxo(input: Self.input(0x11, 0))
        #expect(found?.0.input == Self.input(0x11, 0))
        #expect(found?.0.output.amount.coin == 5_000_000)
    }

    /// The matching output is picked even when the server sends others first.
    @Test func aUTxORPCReplyPicksTheMatchingInput() async throws {
        var chain = FakeUTxORPCChain()
        chain.utxos = [
            try UTxORPCTests.utxo(0x22, 0, lovelace: 9_000_000),
            try UTxORPCTests.utxo(0x11, 0, lovelace: 5_000_000),
        ]
        chain.readUtxosIgnoresKeys = true
        let found = try await UTxORPCTests.context(chain).utxo(input: Self.input(0x11, 0))
        #expect(found?.0.output.amount.coin == 5_000_000)
    }

    #if NODESOCKET
    @Test func aNodeReplyForAnotherInputIsIgnored() throws {
        let address = try Self.address
        let other = UTxO(input: Self.input(0x22, 0), output: TransactionOutput(address: address, amount: Value(coin: 1)))
        let wanted = UTxO(input: Self.input(0x11, 0), output: TransactionOutput(address: address, amount: Value(coin: 2)))
        #expect(NodeSocketChainContext.utxo([other], matching: Self.input(0x11, 0)) == nil)
        #expect(NodeSocketChainContext.utxo([other, wanted], matching: Self.input(0x11, 0)) == wanted)
    }
    #endif

    // MARK: - UTxO RPC submitted transaction id

    /// The id comes from the submitted bytes; a server reporting another one
    /// is an error, not the answer.
    @Test func aUTxORPCSubmitEchoingAnotherIdThrows() async throws {
        let (_, cbor) = try await UTxORPCTests.mintingChain()
        var chain = FakeUTxORPCChain()
        chain.submitEchoOverride = Data(repeating: 0xC0, count: 32)
        do {
            _ = try await UTxORPCTests.context(chain).submitTxCBOR(cbor: cbor)
            Issue.record("submit should have failed")
        } catch CardanoChainError.transactionFailed(let message) {
            #expect(message?.contains(String(repeating: "c0", count: 32)) == true)
        }
    }

    @Test func aUTxORPCSubmitOfNonTransactionCBORThrows() async throws {
        await #expect(throws: CardanoChainError.self) {
            try await UTxORPCTests.context().submitTxCBOR(cbor: Data([0x84]))
        }
    }

    // MARK: - Next operational certificate counter

    #if NODESOCKET
    @Test func aNodeCounterWithNoSuccessorThrows() throws {
        #expect(throws: CardanoChainError.self) {
            try NodeSocketChainContext.opCertCounts(onChain: UInt64(Int.max))
        }
        #expect(try NodeSocketChainContext.opCertCounts(onChain: 7) == (7, 8))
        #expect(try NodeSocketChainContext.opCertCounts(onChain: nil) == (-1, 0))
    }
    #endif

    #if CLIBACKENDS
    static func kesJSON(onChain: String) -> Data {
        Data("""
            {"qKesNodeStateOperationalCertificateNumber": \(onChain),
             "qKesOnDiskOperationalCertificateNumber": 3,
             "qKesStartKesInterval": 100}
            """.utf8)
    }

    @Test func aCLICounterWithNoSuccessorThrows() throws {
        #expect(throws: CardanoChainError.self) {
            try CardanoCliChainContext.kesPeriodInfo(json: Self.kesJSON(onChain: String(Int.max)))
        }
        let info = try CardanoCliChainContext.kesPeriodInfo(json: Self.kesJSON(onChain: "4"))
        #expect(info.onChainOpCertCount == 4)
        #expect(info.nextChainOpCertCount == 5)
        let fresh = try CardanoCliChainContext.kesPeriodInfo(json: Self.kesJSON(onChain: "null"))
        #expect(fresh.onChainOpCertCount == -1)
        #expect(fresh.nextChainOpCertCount == 0)
    }
    #endif

    // MARK: - Era from the protocol version, not mainnet's epoch table

    /// Preprod at an early epoch: mainnet's table would say Byron; the
    /// protocol version says the real era.
    @Test(arguments: [(UInt32(10), Era.conway), (8, .babbage), (6, .alonzo)])
    func aUTxORPCEraFallbackFollowsTheProtocolVersion(_ major: UInt32, _ era: Era) async throws {
        var chain = FakeUTxORPCChain()
        chain.nodeService = false
        chain.tipSlot = 200_000
        chain.params.protocolVersion = .with { $0.major = major; $0.minor = 0 }
        let context = UTxORPCTests.context(chain, network: .preprod)
        #expect(try await context.era() == era)
        #expect(try await context.chainTip().era == era.rawValue)
    }

    #if NODESOCKET
    /// The node backend reads the era off the protocol parameters too.
    @Test func aNodeEraFollowsTheProtocolVersion() async throws {
        var chain = FakeUTxORPCChain()
        chain.params.protocolVersion = .with { $0.major = 9; $0.minor = 1 }
        let params = try await UTxORPCTests.context(chain).protocolParameters()
        #expect(NodeSocketChainContext.era(of: params) == .conway)
        chain.params.protocolVersion = .with { $0.major = 7; $0.minor = 0 }
        let babbage = try await UTxORPCTests.context(chain).protocolParameters()
        #expect(NodeSocketChainContext.era(of: babbage) == .babbage)
    }
    #endif

    // MARK: - cardano-cli signed transaction file permissions

    #if CLIBACKENDS && canImport(Darwin)
    /// What the mock cardano-cli saw of the `--tx-file` it was handed.
    final class TxFileProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var _paths: [String] = []
        private var _fileModes: [Int] = []
        private var _directoryModes: [Int] = []

        func record(_ arguments: [String]) {
            guard let flag = arguments.firstIndex(of: "--tx-file"), flag + 1 < arguments.count else { return }
            let path = arguments[flag + 1]
            let fileMode = (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? -1
            let directory = (path as NSString).deletingLastPathComponent
            let directoryMode =
                (try? FileManager.default.attributesOfItem(atPath: directory)[.posixPermissions] as? Int) ?? -1
            lock.withLock {
                _paths.append(path)
                _fileModes.append(fileMode)
                _directoryModes.append(directoryMode)
            }
        }

        var paths: [String] { lock.withLock { _paths } }
        var fileModes: [Int] { lock.withLock { _fileModes } }
        var directoryModes: [Int] { lock.withLock { _directoryModes } }
    }

    /// The signed transaction is written 0600 inside a 0700 directory, and
    /// both are gone once the submit returns.
    @Test func theSignedTransactionFileIsPrivate() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)
        let probe = TxFileProbe()
        let txId = "d1662b24fa9fe985fc2dce47455df399cb2e31e1e1819339e885801cc3578908"

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.queryTip),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(.standardOutput([UInt8](CLIResponse.tip100.utf8)))
                    continuation.finish()
                }
            )
            .run(arguments: .any, environment: .any, workingDirectory: .any)
            .willProduce { arguments, _, _ in
                probe.record(arguments)
                return AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(.standardOutput([UInt8](txId.utf8)))
                    continuation.finish()
                }
            }

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)
        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )
        let (_, cbor) = try await UTxORPCTests.mintingChain()
        _ = try await chainContext.submitTxCBOR(cbor: cbor)

        #expect(!probe.paths.isEmpty)
        #expect(probe.fileModes.allSatisfy { $0 == 0o600 })
        #expect(probe.directoryModes.allSatisfy { $0 == 0o700 })
        for path in probe.paths {
            #expect(!FileManager.default.fileExists(atPath: path))
            #expect(!FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent))
        }
    }

    @Test func thePrivateWorkDirectoryIsOwnerOnly() throws {
        let directory = try CardanoCliChainContext.makePrivateWorkDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }
    #endif
}
