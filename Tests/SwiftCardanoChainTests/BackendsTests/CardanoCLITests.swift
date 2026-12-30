#if CLIBACKENDS // CLI-backend tests (Command/Mockable via SwiftCardanoUtils) — CLIBackends trait only
// Depends on `MockCommandRunning` from Mockable's `@Mockable` macro, which
// tuist/Command only applies on macOS (Combine dependency). See
// `MockCardanoCLIClient.swift` for the same gate.
#if canImport(Darwin)

import BigInt
import Command
import Foundation
import Mockable
import Path
import SwiftCardanoCore
import SwiftCardanoNetwork
import SwiftCardanoUtils
import SystemPackage
import Testing

@testable import SwiftCardanoChain

@Suite("CardanoCLI Chain Context Tests")
struct CardanoCLIContextTests {

    @Test(
        "Test Initialization",
        arguments: [
            (Network.mainnet, NetworkId.mainnet),
            (Network.preprod, NetworkId.testnet),
            (Network.preview, NetworkId.testnet),

        ])
    func testInit(_ networks: (Network, NetworkId)) async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: networks.0,
            cli: cli
        )

        let epoch = try await chainContext.epoch()
        let network = chainContext.networkId

        #expect(network == networks.1)
        #expect(epoch == 450)
    }

    @Test(
        "The ttlBuffer argument reaches the CardanoConfig built from explicit paths",
        arguments: [(Int?.none, 3600), (Int?.some(7200), 7200), (Int?.some(0), 0)])
    func testTTLBufferReachesConfig(_ ttl: (argument: Int?, expected: Int)) async throws {
        // A stand-in cardano-cli that only answers `--version`, which is all the
        // CardanoCLI initialiser runs, so no node or real binary is needed.
        let binary = FileManager.default.temporaryDirectory
            .appendingPathComponent("stub-cardano-cli-\(UUID().uuidString)").path
        let script = "#!/bin/sh\necho 'cardano-cli 10.8.0.0 - darwin-x86_64 - ghc-9.6'\n"
        #expect(FileManager.default.createFile(atPath: binary, contents: Data(script.utf8)))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary)
        defer { try? FileManager.default.removeItem(atPath: binary) }

        let context: CardanoCliChainContext
        if let argument = ttl.argument {
            context = try await CardanoCliChainContext(
                nodeConfig: FilePath(configFilePath!),
                binary: FilePath(binary),
                socket: FilePath("/tmp/test-socket"),
                network: .preview,
                ttlBuffer: argument
            )
        } else {
            context = try await CardanoCliChainContext(
                nodeConfig: FilePath(configFilePath!),
                binary: FilePath(binary),
                socket: FilePath("/tmp/test-socket"),
                network: .preview
            )
        }

        let cardanoConfig = await context.cli.cardanoConfig
        #expect(cardanoConfig.ttlBuffer == ttl.expected)
        #expect(cardanoConfig.network == .preview)
    }

    @Test("Test lastBlockSlot")
    func testLastBlockSlot() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let lastBlockSlot = try await chainContext.lastBlockSlot()

        #expect(lastBlockSlot == 123_456_789)
    }

    @Test("Test genesisParameters")
    func testGenesisParameters() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let genesisParameters = try await chainContext.genesisParameters()

        #expect(genesisParameters.activeSlotsCoefficient == unit(1, 20))
        #expect(genesisParameters.epochLength == 86400)
        #expect(genesisParameters.maxKesEvolutions == 62)
        #expect(genesisParameters.maxLovelaceSupply == 45_000_000_000_000_000)
        #expect(genesisParameters.networkId == "Testnet")
        #expect(genesisParameters.networkMagic == 2)
        #expect(genesisParameters.slotLength == 1)
        #expect(genesisParameters.securityParam == 432)
        #expect(genesisParameters.slotsPerKesPeriod == 129600)
        #expect(
            genesisParameters.systemStart
                == ISO8601DateFormatter().date(from: "2022-10-25T00:00:00Z"))
        #expect(genesisParameters.updateQuorum == 5)
    }

    @Test("Test protocolParameters")
    func testProtocolParameters() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.protocolParams),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.protocolParams.utf8))
                    )
                    continuation.finish()
                }
            )

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let protocolParameters = try await chainContext.protocolParameters()

        #expect(protocolParameters.txFeePerByte == 44)
        #expect(protocolParameters.txFeeFixed == 155381)
        // cardano-cli writes the ratios as JSON decimals; core reads them exactly.
        #expect(protocolParameters.executionUnitPrices.priceSteps == nonNegative(721, 10_000_000))
        #expect(protocolParameters.monetaryExpansion == unit(3, 1000))
    }

    @Test("The tip, epoch and protocol parameters are each fetched once within the cache lifetime")
    func testChainStateIsCached() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)
        let paramsArguments = [config.cardano!.cli!.string] + CLICommands.protocolParams
        given(runner)
            .run(arguments: .value(paramsArguments), environment: .any, workingDirectory: .any)
            .willProduce { _, _, _ in
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(.standardOutput([UInt8](CLIResponse.protocolParams.utf8)))
                    continuation.finish()
                }
            }
        let tipArguments = [config.cardano!.cli!.string] + CLICommands.queryTip
        given(runner)
            .run(arguments: .value(tipArguments), environment: .any, workingDirectory: .any)
            .willProduce { _, _, _ in
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(.standardOutput([UInt8](CLIResponse.tip100.utf8)))
                    continuation.finish()
                }
            }

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)
        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        for _ in 0..<3 {
            _ = try await chainContext.protocolParameters()
            _ = try await chainContext.epoch()
        }

        // Before the fix, a synced node never refetched its parameters, and
        // every epoch() call ran cardano-cli again.
        verify(runner)
            .run(arguments: .value(paramsArguments), environment: .any, workingDirectory: .any)
            .called(1)
        verify(runner)
            .run(arguments: .value(tipArguments), environment: .any, workingDirectory: .any)
            .called(1)
    }

    @Test("Test utxos")
    func testUTxOs() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.utxos),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.utxos.utf8))
                    )
                    continuation.finish()
                }
            )

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let address = try Address(
            from: .string(
                "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"
            )
        )

        let utxos = try await chainContext.utxos(address: address)

        #expect(
            utxos[0].input.transactionId.payload.toHex
                == "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58"
        )
    }

    @Test("Test utxo(input:)")
    func testUtxoInput() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let txId = try TransactionId(
            from: .string("39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58"))
        let input = TransactionInput(transactionId: txId, index: 0)

        guard let (utxo, isSpent) = try await chainContext.utxo(input: input) else {
            #expect(Bool(false), "Expected UTxO to be found")
            return
        }

        #expect(
            utxo.input.transactionId.payload.toHex
                == "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58")
        #expect(utxo.input.index == 0)
        #expect(utxo.output.amount.coin == 708_864_940)
        #expect(isSpent == false)
        // The inline datum is read from inlineDatumRaw, its CBOR.
        guard case .data(let datum)? = utxo.output.datumOption?.datum else {
            Issue.record("Expected an inline datum")
            return
        }
        #expect(try datum.toCBORHex() == CLIResponse.utxoInlineDatumRaw)
    }

    @Test("A UTxO's inline datum is read from its CBOR, so integers past 128 bits are exact")
    func testUtxoDatumFromCBOR() throws {
        // CBOR tag 2 (positive bignum) of 2^136: 0x01 followed by 17 zero bytes.
        let bignum = "c252" + "01" + String(repeating: "00", count: 17)
        let datum = try #require(try CardanoCliChainContext.datumOption(
            ["inlineDatumRaw": .string(bignum), "inlineDatum": ["int": 1]], "test"))
        guard case .data(let data) = datum.datum else {
            Issue.record("Expected Plutus data")
            return
        }
        #expect(try data.toCBORHex() == bignum)

        #expect(try CardanoCliChainContext.datumOption(["inlineDatum": nil], "test") == nil)
        #expect(try CardanoCliChainContext.datumOption([:], "test") == nil)
    }

    @Test("An output's lovelace and token quantities are read up to UInt64.max, and past it throw")
    func testOutputValueBounds() throws {
        let policy = String(repeating: "ab", count: 28)
        let max = try ChainJSON.decode(
            Data(#"{"lovelace": 18446744073709551615, "\#(policy)": {"01": 18446744073709551615}}"#.utf8), "test")
        let value = try CardanoCliChainContext.outputValue(max.object ?? [:], "test")
        #expect(value.coin == BigInt(UInt64.max))
        let policyHash = ScriptHash(payload: Data(hexString: policy)!)
        #expect(value.multiAsset[policyHash]?[AssetName(from: "01")] == BigInt(UInt64.max))
        // Past UInt64, and past the 38 digits a Decimal keeps, which JSONDecoder truncates.
        for big in ["18446744073709551616", "123456789012345678901234567890123456789012345"] {
            let json = try ChainJSON.decode(Data(#"{"lovelace": \#(big)}"#.utf8), "test")
            #expect(throws: CardanoChainError.self) {
                try CardanoCliChainContext.outputValue(json.object ?? [:], "test")
            }
            let asset = try ChainJSON.decode(Data(#"{"\#(policy)": {"01": \#(big)}}"#.utf8), "test")
            #expect(throws: CardanoChainError.self) {
                try CardanoCliChainContext.outputValue(asset.object ?? [:], "test")
            }
        }
    }

    @Test("Stake distributions are read exactly in both shapes, and a bad stake throws")
    func testStakeDistributionExact() throws {
        let pairs = try CardanoCliChainContext.stakeDistribution(
            Data(#"[["drep-alwaysAbstain", 18446744073709551615]]"#.utf8), "test")
        #expect(pairs.first?.stake == UInt64.max)
        let object = try CardanoCliChainContext.stakeDistribution(
            Data(#"{"keyHash-ab": {"lovelace": 9007199254740993}}"#.utf8), "test")
        #expect(object.first?.stake == 9_007_199_254_740_993)
        for bad in [#"[["k", 1.5]]"#, #"[["k", null]]"#, #"[["k"]]"#, #"{"k": true}"#, #""nope""#] {
            #expect(throws: CardanoChainError.self) {
                try CardanoCliChainContext.stakeDistribution(Data(bad.utf8), "test")
            }
        }
    }

    @Test("Committee state entries read their status, hot credential and shape strictly")
    func testCommitteeStateReading() throws {
        let hash = String(repeating: "ab", count: 28)
        let data = Data(#"""
            {"committee": {"scriptHash-\#(hash)": {"expiration": 726, "status": "Active",
              "hotCredsAuthStatus": {"tag": "MemberAuthorized", "contents": {"keyHash": "\#(hash)"}}}},
             "threshold": 0.6666666666666666667}
            """#.utf8)
        let (root, committee) = try CardanoCliChainContext.committeeMembers(data)
        let entry = try #require(committee.values.first?.object)
        #expect(CardanoCliChainContext.committeeStatus(entry) == .active)
        #expect(try CardanoCliChainContext.authorizedHotCredential(entry)?.credential.payload.toHex == hash)
        // The threshold keeps every digit a Double would round away.
        let threshold = try #require(try GovernanceParsing.parseThreshold(root["threshold"]))
        #expect(threshold.numerator == 6_666_666_666_666_666_667 && threshold.denominator == 10_000_000_000_000_000_000)

        #expect(try CardanoCliChainContext.committeeMembers(Data(#"{"committee": null}"#.utf8)).committee.isEmpty)
        #expect(throws: CardanoChainError.self) {
            try CardanoCliChainContext.committeeMembers(Data(#"{"committee": []}"#.utf8))
        }
    }

    @Test("A governance action id matches only its own transaction and index")
    func testActionIdMatches() {
        let id: ChainJSON = ["txId": "AB", "govActionIx": 2]
        #expect(CardanoCliChainContext.actionIdMatches(id, txHash: "ab", index: 2))
        #expect(!CardanoCliChainContext.actionIdMatches(id, txHash: "ab", index: 3))
        #expect(!CardanoCliChainContext.actionIdMatches(["txId": "ab", "govActionIx": 2.5], txHash: "ab", index: 2))
    }

    @Test("An inline datum given only as JSON throws rather than being read through Double")
    func testUtxoDatumJSONOnly() {
        #expect(throws: CardanoChainError.self) {
            try CardanoCliChainContext.datumOption(["inlineDatum": ["int": 1e40]], "test")
        }
        #expect(throws: CardanoChainError.self) {
            try CardanoCliChainContext.datumOption(["inlineDatumRaw": "zz"], "test")
        }
    }

    @Test("A cancelled submission ends with CancellationError, after the id was read")
    func cancelledSubmission() async throws {
        struct Runner: CommandRunning {
            let base: MockCommandRunning
            func run(
                arguments: [String], environment: [String: String], workingDirectory: Path.AbsolutePath?
            ) -> AsyncThrowingStream<CommandEvent, any Error> {
                if arguments.contains("submit") {
                    return AsyncThrowingStream { $0.finish(throwing: CancellationError()) }
                }
                if arguments.contains("txid") {
                    return AsyncThrowingStream {
                        $0.yield(.standardOutput([UInt8](String(repeating: "ab", count: 32).utf8)))
                        $0.finish()
                    }
                }
                return base.run(
                    arguments: arguments, environment: environment, workingDirectory: workingDirectory)
            }
        }
        let config = createMockConfig()
        let runner = Runner(base: createCardaonCLIMockCommandRunner(config: config))
        let context = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!), network: .preview,
            cli: CardanoCLI(configuration: config, commandRunner: runner))
        await #expect(throws: CancellationError.self) { _ = try await context.submitTxCBOR(cbor: Data([0x80])) }
    }

    @Test("Test submitTxCBOR")
    func testSubmitTxCBOR() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.queryTip),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.tip100.utf8))
                    )
                    continuation.finish()
                }
            )
            .run(
                arguments: .matching { $0.contains("submit") },
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([])
                    )
                    continuation.finish()
                }
            )
            .run(
                arguments: .matching { $0.contains("txid") },
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput(
                            [UInt8](
                                "d1662b24fa9fe985fc2dce47455df399cb2e31e1e1819339e885801cc3578908"
                                    .utf8)
                        )
                    )
                    continuation.finish()
                }
            )
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.queryTip),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.tip100.utf8))
                    )
                    continuation.finish()
                }
            )
            .run(
                arguments: .matching { $0.contains("submit") },
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([])
                    )
                    continuation.finish()
                }
            )
            .run(
                arguments: .matching { $0.contains("txid") },
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput(
                            [UInt8](
                                "d1662b24fa9fe985fc2dce47455df399cb2e31e1e1819339e885801cc3578908"
                                    .utf8)
                        )
                    )
                    continuation.finish()
                }
            )
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.queryTip),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.tip100.utf8))
                    )
                    continuation.finish()
                }
            )
            .run(
                arguments: .matching { $0.contains("submit") },
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([])
                    )
                    continuation.finish()
                }
            )
            .run(
                arguments: .matching { $0.contains("txid") },
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput(
                            [UInt8](
                                "d1662b24fa9fe985fc2dce47455df399cb2e31e1e1819339e885801cc3578908"
                                    .utf8)
                        )
                    )
                    continuation.finish()
                }
            )

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let txCBOR =
            "84a70081825820b35a4ba9ef3ce21adcd6879d08553642224304704d206c74d3ffb3e6eed3ca28000d80018182581d60cc30497f4ff962f4c1dca54cceefe39f86f1d7179668009f8eb71e598200a1581cec8b7d1dd0b124e8333d3fa8d818f6eac068231a287554e9ceae490ea24f5365636f6e6454657374746f6b656e1a009896804954657374746f6b656e1a00989680021a000493e00e8009a1581cec8b7d1dd0b124e8333d3fa8d818f6eac068231a287554e9ceae490ea24f5365636f6e6454657374746f6b656e1a009896804954657374746f6b656e1a00989680075820592a2df0e091566969b3044626faa8023dabe6f39c78f33bed9e105e55159221a200828258206443a101bdb948366fc87369336224595d36d8b0eee5602cba8b81a024e584735840846f408dee3b101fda0f0f7ca89e18b724b7ca6266eb29775d3967d6920cae7457accb91def9b77571e15dd2ede38b12cf92496ce7382fa19eb90ab7f73e49008258205797dc2cc919dfec0bb849551ebdf30d96e5cbe0f33f734a87fe826db30f7ef95840bdc771aa7b8c86a8ffcbe1b7a479c68503c8aa0ffde8059443055bf3e54b92f4fca5e0b9ca5bb11ab23b1390bb9ffce414fa398fc0b17f4dc76fe9f7e2c99c09018182018482051a075bcd1582041a075bcd0c8200581c9139e5c0a42f0f2389634c3dd18dc621f5594c5ba825d9a8883c66278200581c835600a2be276a18a4bebf0225d728f090f724f4c0acd591d066fa6ff5d90103a100a11902d1a16b7b706f6c6963795f69647da16d7b706f6c6963795f6e616d657da66b6465736372697074696f6e6a3c6f7074696f6e616c3e65696d6167656a3c72657175697265643e686c6f636174696f6ea367617277656176656a3c6f7074696f6e616c3e6568747470736a3c6f7074696f6e616c3e64697066736a3c72657175697265643e646e616d656a3c72657175697265643e667368613235366a3c72657175697265643e64747970656a3c72657175697265643e"

        let tx = try Transaction.fromCBORHex(txCBOR)

        let txId1 = try await chainContext.submitTx(tx: .transaction(tx))
        let txId2 = try await chainContext.submitTx(tx: .bytes(txCBOR.toData))
        let txId3 = try await chainContext.submitTx(tx: .string(txCBOR))

        #expect(
            txId1 == "d1662b24fa9fe985fc2dce47455df399cb2e31e1e1819339e885801cc3578908"
        )
        #expect(
            txId2 == "d1662b24fa9fe985fc2dce47455df399cb2e31e1e1819339e885801cc3578908"
        )
        #expect(
            txId3 == "d1662b24fa9fe985fc2dce47455df399cb2e31e1e1819339e885801cc3578908"
        )
    }

    @Test("Test stakeAddressInfo")
    func testStakeAddressInfo() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.stakeAddressInfo),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.stakeAddressInfo.utf8))
                    )
                    continuation.finish()
                }
            )

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let address = try Address(
            from: .string(
                "stake_test1upyz3gk6mw5he20apnwfn96cn9rscgvmmsxc9r86dh0k66gswf59n"
            )
        )

        let stakeAddressInfo = try await chainContext.stakeAddressInfo(address: address)

        #expect(
            stakeAddressInfo[0].address
                == "stake_test1upyz3gk6mw5he20apnwfn96cn9rscgvmmsxc9r86dh0k66gswf59n"
        )
        #expect(
            stakeAddressInfo[0].stakeRegistrationDeposit == 2_000_000
        )
        #expect(
            stakeAddressInfo[0].rewardAccountBalance == 100_000_000_000
        )
        #expect(
            try stakeAddressInfo[0].stakeDelegation?.id()
                == "pool1m5947rydk4n0ywe6ctlav0ztt632lcwjef7fsy93sflz7ctcx6z"
        )
        #expect(
            try stakeAddressInfo[0].voteDelegation?
                .id((.hex, .cip105)) == "b02f7b335aebf284bbdc20bdc3b59e4e183ae2cfc47ad2d8bc19a241"
        )
    }

    @Test("Test stakePools")
    func testStakePools() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.stakePools),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.stakePools.utf8))
                    )
                    continuation.finish()
                }
            )

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let stakePools = try await chainContext.stakePools()

        #expect(
            try stakePools[0].id() == "pool1qqa8tkycj4zck4sy7n8mqr22x5g7tvm8hnp9st95wmuvvtw28th"
        )
    }

    @Test("Test kesPeriodInfo throws without opCert")
    func testKESPeriodInfoThrowsWithoutOpCert() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        await #expect(throws: CardanoChainError.self) {
            _ = try await chainContext.kesPeriodInfo(pool: nil, opCert: nil)
        }
    }

    @Test("Test stakePoolInfo")
    func testStakePoolInfo() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.poolState),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.poolState.utf8))
                    )
                    continuation.finish()
                }
            )

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.stakeSnapshot),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.stakeSnapshot.utf8))
                    )
                    continuation.finish()
                }
            )

        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.protocolState),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(
                        .standardOutput([UInt8](CLIResponse.protocolState.utf8))
                    )
                    continuation.finish()
                }
            )

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let poolInfo = try await chainContext.stakePoolInfo(
            poolId: "pool1m5947rydk4n0ywe6ctlav0ztt632lcwjef7fsy93sflz7ctcx6z"
        )
        let poolParams = poolInfo.poolParams

        // Verify pool operator
        let poolOperatorKey = PoolOperator(poolKeyHash: poolParams.poolOperator)
        #expect(
            try poolOperatorKey.id(.hex)
                == "dd0b5f0c8db566f23b3ac2ffd63c4b5ea2afe1d2ca7c9810b1827e2f"
        )

        // Verify VRF key hash
        #expect(
            poolParams.vrfKeyHash.payload.toHex
                == "adbafc4eae2ee532f0f0dc47e502debbfd1436bd16abfafe24e2af6db4bd149d"
        )

        // Verify pledge and cost
        #expect(poolParams.pledge == 10_000_000_000)
        #expect(poolParams.cost == 340_000_000)

        // Verify margin (0.05 = 5%)
        let expectedMargin =
            Double(poolParams.margin.numerator) / Double(poolParams.margin.denominator)
        #expect(abs(expectedMargin - 0.05) < 0.0001)

        // Verify pool owners
        #expect(poolParams.poolOwners.count == 1)
        #expect(
            poolParams.poolOwners.asArray[0].payload.toHex
                == "89218aeaab042f371399f159a08168b43a23f7c3b3db5c3a4c77a18e"
        )

        // Verify relays
        #expect(poolParams.relays?.count == 2)
        if case .singleHostAddr(let addr) = poolParams.relays?[0] {
            #expect(addr.port == 3001)
            #expect(addr.ipv4?.address == "1.2.3.4")
        } else {
            Issue.record("Expected singleHostAddr relay")
        }
        if case .singleHostName(let name) = poolParams.relays?[1] {
            #expect(name.port == 3002)
            #expect(name.dnsName == "relay1.example.com")
        } else {
            Issue.record("Expected singleHostName relay")
        }

        // Verify metadata
        #expect(poolParams.poolMetadata != nil)
        #expect(
            poolParams.poolMetadata?.url?.absoluteString == "https://meta.example.com/pool.json")
        #expect(
            poolParams.poolMetadata?.poolMetadataHash?.payload.toHex
                == "db7b7e2943b84fe628fd75eb3cc01fc5c136a0a1dbc2cfb5fdeee6afdd943af1"
        )

        // Verify stake snapshot fields (stakeSet used for active stake)
        #expect(poolInfo.activeStake == 4_900_000_000_000)
        #expect(poolInfo.livePledge == nil)
        #expect(poolInfo.liveStake == nil)
        // opcertCounter from protocolState
        #expect(poolInfo.opcertCounter == 7)
        // activeSize = stakeSet / total.stakeSet
        let expectedActiveSize = Decimal(4_900_000_000_000) / Decimal(24_900_000_000_000_000)
        #expect(poolInfo.activeSize == expectedActiveSize)
    }

    @Test("Test treasury")
    func testTreasury() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let treasury = try await chainContext.treasury()

        #expect(treasury == Coin(1_000_000_000_000_000))
    }

    @Test(
        "Test drepInfo",
        arguments: [
            (
                DRep(credential: .alwaysAbstain),
                DRepInfo(
                    active: true,
                    drep: DRep(credential: .alwaysAbstain),
                    stake: Coin(8_784_205_971_620_742),
                    status: .registered
                )
            ),
            (
                DRep(credential: .alwaysNoConfidence),
                DRepInfo(
                    active: true,
                    drep: DRep(credential: .alwaysNoConfidence),
                    stake: Coin(194_879_536_262_091),
                    status: .registered
                )
            ),
            (
                try DRep.fromBech32("drep1kqhhkv66a0egfw7uyz7u8dv7fcvr4ck0c3ad9k9urx3yzhefup0"),
                DRepInfo(
                    active: true,
                    drep: try DRep.fromBech32(
                        "drep1kqhhkv66a0egfw7uyz7u8dv7fcvr4ck0c3ad9k9urx3yzhefup0"),
                    anchor: Anchor(
                        anchorUrl: try Url("https://anchor.test"),
                        anchorDataHash: AnchorDataHash(
                            payload: Data(
                                hex:
                                    "35aeb21ba4be07cf9fda041b635f107ef978238b3fccae9be1b571518ce9d1b7"
                            )
                        )
                    ),
                    deposit: Coin(500_000_000),
                    stake: Coin(305_554_989_074),
                    expiry: 639,
                    status: .registered
                )
            ),
            (
                DRep(
                    credential: .scriptHash(
                        ScriptHash(
                            payload: Data(
                                hex: "5a5ba42f130741d62384c390cfc84d9ceecc8a4bef38059ff18ba74b"
                            )
                        )
                    )),
                DRepInfo(
                    active: true,
                    drep: DRep(
                        credential: .scriptHash(
                            ScriptHash(
                                payload: Data(
                                    hex: "5a5ba42f130741d62384c390cfc84d9ceecc8a4bef38059ff18ba74b"
                                )
                            )
                        )),
                    anchor: Anchor(
                        anchorUrl: try Url("https://anchor.test"),
                        anchorDataHash: AnchorDataHash(
                            payload: Data(
                                hex:
                                    "35aeb21ba4be07cf9fda041b635f107ef978238b3fccae9be1b571518ce9d1b7"
                            )
                        )
                    ),
                    deposit: Coin(500_000_000),
                    stake: Coin(305_554_989_074),
                    expiry: 639,
                    status: .registered
                )
            ),
        ]
    )
    func testDRepInfo(of drep: DRep, drepInfo: DRepInfo) async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let result = try await chainContext.drepInfo(drep: drep)

        #expect(drepInfo == result)
    }

    @Test
    func testGovActionInfo() async throws {
        let config = createMockConfig()
        let commandRunner = createCardaonCLIMockCommandRunner(config: config)
        let cli = try await CardanoCLI(
            configuration: config,
            commandRunner: commandRunner
        )
        let chainContext = try await CardanoCliChainContext(cli: cli)

        let txHash = "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531"
        let govActionID = GovActionID(
            transactionID: TransactionId(payload: Data(hex: txHash)),
            govActionIndex: 1
        )

        let govActionInfo = try await chainContext.govActionInfo(govActionID: govActionID)

        #expect(govActionInfo.govActionId == govActionID)
        if case .treasuryWithdrawalsAction(let action) = govActionInfo.govAction {
            #expect(action.withdrawals.count == 1)
        } else {
            Issue.record("Expected treasuryWithdrawalsAction, got \(govActionInfo.govAction)")
        }
        #expect(govActionInfo.proposedIn == 100)
        #expect(govActionInfo.expiresAfter == 120)
    }

    @Test("Test committeeMemberInfo")
    func testCommitteeMemberInfo() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)

        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)

        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        // Create a committee cold credential from the test data hash
        let coldKeyHash = try ScriptHash(
            from: .string("13493790d9b03483a1e1e684ea4faf1ee48a58f402574e7f2246f4d4"))
        let coldCredential = CommitteeColdCredential(
            credential: .scriptHash(coldKeyHash)
        )

        let memberInfo = try await chainContext.committeeMemberInfo(cold: coldCredential)

        // Verify cold credential matches
        #expect(memberInfo.coldCredential == coldCredential)

        // Verify expiration epoch
        #expect(memberInfo.expiration == 653)

        // Verify expiration status
        #expect(memberInfo.status == .active)
    }

    @Test("Test govActionVotes")
    func testGovActionVotes() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)
        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)
        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let txHash = "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531"
        let govActionID = GovActionID(
            transactionID: TransactionId(payload: Data(hex: txHash)),
            govActionIndex: 1
        )

        let votes = try await chainContext.govActionVotes(govActionID: govActionID)

        #expect(votes.govActionId == govActionID)
        #expect(votes.deposit == Coin(100_000_000_000))
        #expect(votes.committeeVotes.count == 1)
        #expect(votes.committeeVotes.first?.vote == .yes)
        #expect(votes.dRepVotes.count == 1)
        #expect(votes.dRepVotes.first?.vote == .abstain)
        #expect(votes.stakePoolVotes.count == 1)
        #expect(votes.stakePoolVotes.first?.vote == .no)
        #expect(votes.anchor?.anchorUrl.absoluteString == "https://anchor.test")
        if case .treasuryWithdrawalsAction = votes.govAction {
        } else {
            Issue.record("Expected treasuryWithdrawalsAction, got \(votes.govAction)")
        }
    }

    static let brokenReturnAddrs: [String] = [
        // No return account at all: every proposal has one.
        #""returnAddr": null,"#,
        // A credential with no network, which is not guessed.
        #""returnAddr": {"credential": {"keyHash": "9139e5c0a42f0f2389634c3dd18dc621f5594c5ba825d9a8883c6627"}},"#,
        // A key hash that is not 28 bytes.
        #""returnAddr": {"credential": {"keyHash": "9139e5"}, "network": "Testnet"},"#,
    ]

    @Test("A cardano-cli proposal with a missing or invalid return account throws instead of reading as empty",
          arguments: brokenReturnAddrs)
    func testGovActionVotesBadReturnAddr(_ returnAddr: String) async throws {
        let govState = CLIResponse.govState.replacingOccurrences(
            of: #""returnAddr":\s*\{[^{}]*\{[^{}]*\}[^{}]*\},"#, with: returnAddr, options: .regularExpression)
        #expect(govState != CLIResponse.govState)
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config, govState: govState)
        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)
        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )
        let govActionID = GovActionID(
            transactionID: TransactionId(
                payload: Data(hex: "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531")),
            govActionIndex: 1
        )
        await #expect(throws: CardanoChainError.self) {
            _ = try await chainContext.govActionVotes(govActionID: govActionID)
        }
    }

    /// The gov-state fixture with its proposal's action replaced by `action` (ledger JSON).
    private func cliContext(govAction action: String) async throws -> CardanoCliChainContext {
        var root = try #require(
            try JSONSerialization.jsonObject(with: Data(CLIResponse.govState.utf8)) as? [String: Any])
        var proposals = try #require(root["proposals"] as? [[String: Any]])
        var procedure = try #require(proposals[0]["proposalProcedure"] as? [String: Any])
        procedure["govAction"] = try JSONSerialization.jsonObject(with: Data(action.utf8))
        proposals[0]["proposalProcedure"] = procedure
        root["proposals"] = proposals
        let govState = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        let config = createMockConfig()
        let cli = try await CardanoCLI(
            configuration: config, commandRunner: createCardaonCLIMockCommandRunner(config: config, govState: govState))
        return try await CardanoCliChainContext(nodeConfig: FilePath(configFilePath!), network: .preview, cli: cli)
    }

    private static let cliProposal = GovActionID(
        transactionID: TransactionId(payload: Data(hex: "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531")),
        govActionIndex: 1)

    static let withAndWithoutPrevious: [Bool] = [true, false]

    @Test("cardano-cli reads a hard fork's previous action, or none", arguments: withAndWithoutPrevious)
    func testGovActionPreviousID(_ previous: Bool) async throws {
        let context = try await cliContext(govAction: GovActionPreviousIDTests.ledgerHardFork(previous))
        let votes = try await context.govActionVotes(govActionID: Self.cliProposal)
        GovActionPreviousIDTests.check(votes.govAction, previous: previous)
    }

    @Test("cardano-cli keeps a committee update's removals and additions apart")
    func testGovActionCommitteeApart() async throws {
        let context = try await cliContext(govAction: GovActionPreviousIDTests.ledgerCommittee)
        let votes = try await context.govActionVotes(govActionID: Self.cliProposal)
        GovActionPreviousIDTests.check(votes.govAction, previous: true)
    }

    static let badDistributions: [String] = [
        // A null stake is not 0: the ledger keeps a stake for every DRep in the distribution.
        #"{"drep-keyHash-002e87e32c1735bef2af2825943a9c06714857d1fc19385b86e429a3": null}"#,
        #"[["drep-keyHash-002e87e32c1735bef2af2825943a9c06714857d1fc19385b86e429a3", null]]"#,
        // A pair that is not [key, stake].
        #"[["drep-alwaysAbstain"]]"#,
        // A key that is not a DRep.
        #"{"drep-somethingElse": 1}"#,
    ]

    @Test("A cardano-cli DRep stake distribution entry with a null stake or bad shape throws",
          arguments: badDistributions)
    func testDRepStakeDistributionRejects(_ output: String) async throws {
        let config = createMockConfig()
        let cli = try await CardanoCLI(
            configuration: config,
            commandRunner: createCardaonCLIMockCommandRunner(config: config, drepStakeDistribution: output))
        let context = try await CardanoCliChainContext(nodeConfig: FilePath(configFilePath!), network: .preview, cli: cli)
        await #expect(throws: (any Error).self) { _ = try await context.drepStakeDistribution() }
    }

    @Test("A proposal no longer in the gov state has no action body, not a stand-in info action")
    func testGovActionInfoGoneProposal() async throws {
        let config = createMockConfig()
        let cli = try await CardanoCLI(
            configuration: config, commandRunner: createCardaonCLIMockCommandRunner(config: config))
        let context = try await CardanoCliChainContext(nodeConfig: FilePath(configFilePath!), network: .preview, cli: cli)
        let gone = GovActionID(
            transactionID: TransactionId(payload: Data(repeating: 0x77, count: 32)), govActionIndex: 0)
        let info = try await context.govActionInfo(govActionID: gone)
        #expect(info.govAction == nil)
        #expect(info.status == .expired)

        // One that is still there carries its action. (The mock serves each command's
        // output once, so a fresh context.)
        let present = try await cliContext(govAction: GovActionPreviousIDTests.ledgerHardFork(false))
            .govActionInfo(govActionID: Self.cliProposal)
        guard case .hardForkInitiationAction? = present.govAction else {
            Issue.record("Expected the proposal's hard fork, got \(String(describing: present.govAction))")
            return
        }
    }

    /// A transaction with no inputs or scripts: evaluating it needs only the protocol
    /// parameters and the slot timeline.
    private static func emptyTransaction() throws -> Data {
        try Transaction(
            transactionBody: TransactionBody(inputs: .list([]), outputs: [], fee: 0),
            transactionWitnessSet: TransactionWitnessSet()
        ).toCBORData()
    }

    /// The mock runner, also answering `query protocol-parameters`.
    private static func evaluationRunner(_ config: Config) -> MockCommandRunning {
        let runner = createCardaonCLIMockCommandRunner(config: config)
        given(runner)
            .run(
                arguments: .value([config.cardano!.cli!.string] + CLICommands.protocolParams),
                environment: .any,
                workingDirectory: .any
            )
            .willReturn(
                AsyncThrowingStream<CommandEvent, any Error> { continuation in
                    continuation.yield(.standardOutput([UInt8](CLIResponse.protocolParams.utf8)))
                    continuation.finish()
                }
            )
        return runner
    }

    @Test("A known network's slot timeline is the built-in one, and evaluation uses it")
    func testSlotTimelineKnownNetwork() async throws {
        let config = createMockConfig()
        let cli = try await CardanoCLI(
            configuration: config, commandRunner: Self.evaluationRunner(config))
        let context = try await CardanoCliChainContext(nodeConfig: FilePath(configFilePath!), network: .preview, cli: cli)

        // The fixture genesis is preview's (network magic 2).
        #expect(try await context.slotTimeline() == .preview)
        let units = try await context.evaluateTxCBOR(cbor: Self.emptyTransaction())
        #expect(units.isEmpty)
    }

    @Test("Evaluation throws when the genesis behind the slot timeline cannot be read")
    func testSlotTimelineGenesisFailure() async throws {
        // A node config whose genesis files are not beside it.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chain-no-genesis-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.json").path
        try FileManager.default.copyItem(atPath: configFilePath!, toPath: path)

        let config = createMockConfig(configPath: path)
        let cli = try await CardanoCLI(configuration: config, commandRunner: Self.evaluationRunner(config))
        let context = try await CardanoCliChainContext(nodeConfig: FilePath(path), network: .preview, cli: cli)

        await #expect(throws: (any Error).self) {
            _ = try await context.evaluateTxCBOR(cbor: Self.emptyTransaction())
        }
    }

    @Test("Test govActionsAll")
    func testGovActionsAll() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)
        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)
        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let all = try await chainContext.govActionsAll()

        #expect(all.count == 1)
        #expect(
            all.first?.govActionId.transactionID.payload.toHex
                == "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531"
        )
        #expect(all.first?.govActionId.govActionIndex == 1)
    }

    @Test("Test drepStakeDistribution")
    func testDRepStakeDistribution() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)
        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)
        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let entries = try await chainContext.drepStakeDistribution()

        // Fixture mirrors real cardano-cli output: 2 always* + 3 keyHash entries.
        #expect(entries.count == 5)
        let alwaysAbstain = entries.first(where: {
            if case .alwaysAbstain = $0.drep.credential { return true }
            return false
        })
        #expect(alwaysAbstain?.stake == 8_784_205_971_620_742)
        let alwaysNoConfidence = entries.first(where: {
            if case .alwaysNoConfidence = $0.drep.credential { return true }
            return false
        })
        #expect(alwaysNoConfidence?.stake == 194_879_536_262_091)
    }

    @Test("Test spoStakeDistribution")
    func testSPOStakeDistribution() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)
        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)
        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let entries = try await chainContext.spoStakeDistribution()

        #expect(entries.count == 2)
        let stakes = Set(entries.map { $0.stake })
        #expect(stakes.contains(1_234_567_890))
        #expect(stakes.contains(9_876_543_210))
    }

    @Test("Test committeeState")
    func testCommitteeState() async throws {
        let config = createMockConfig()
        let runner = createCardaonCLIMockCommandRunner(config: config)
        let cli = try await CardanoCLI(configuration: config, commandRunner: runner)
        let chainContext = try await CardanoCliChainContext(
            nodeConfig: FilePath(configFilePath!),
            network: .preview,
            cli: cli
        )

        let state = try await chainContext.committeeState()

        #expect(state.threshold == unit(2, 3))
        #expect(state.members.count == 1)
        let member = try #require(state.members.first)
        #expect(member.expiration == EpochNumber(653))
        if case .active? = member.status {
        } else {
            Issue.record("Expected active status")
        }
        #expect(member.hotCredential != nil)
    }
}

#endif // canImport(Darwin)

#endif
