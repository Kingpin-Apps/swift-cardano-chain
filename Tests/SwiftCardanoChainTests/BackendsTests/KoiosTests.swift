import Foundation
import OpenAPIRuntime
import SwiftCardanoCore
import SwiftKoios
import Testing

@testable import SwiftCardanoChain

@Suite("Koios Chain Context Tests")
struct KoiosChainContextTests {
    @Test(
        "Test Initialization",
        arguments: [
            (SwiftCardanoCore.Network.mainnet, NetworkId.mainnet),
            (SwiftCardanoCore.Network.preprod, NetworkId.testnet),
            (SwiftCardanoCore.Network.preview, NetworkId.testnet),
        ])
    func testInit(_ networks: (SwiftCardanoCore.Network, NetworkId)) async throws {
        let koiosNetwork: SwiftKoios.Network
        switch networks.0 {
        case .mainnet:
            koiosNetwork = .mainnet
        case .preprod:
            koiosNetwork = .preprod
        case .preview:
            koiosNetwork = .preview
        default:
            koiosNetwork = .mainnet
        }

        let chainContext = try await KoiosChainContext(
            network: networks.0,
            client: Client(
                serverURL: try koiosNetwork.url(),
                transport: KoiosMockTransport()
            )
        )

        let epoch = try await chainContext.epoch()
        let network = chainContext.networkId

        #expect(network == networks.1)
        #expect(epoch == 500)
    }

    @Test("Test lastBlockSlot")
    func testLastBlockSlot() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let lastBlockSlot = try await chainContext.lastBlockSlot()

        #expect(lastBlockSlot == 123_456_789)
    }

    @Test("Test genesisParameters")
    func testGenesisParameters() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let genesisParameters = try await chainContext.genesisParameters()

        #expect(genesisParameters.activeSlotsCoefficient == unit(1, 20))
        #expect(genesisParameters.epochLength == 432000)
        #expect(genesisParameters.maxKesEvolutions == 62)
        #expect(genesisParameters.maxLovelaceSupply == 45_000_000_000_000_000)
        #expect(genesisParameters.networkId == "preview")
        #expect(genesisParameters.networkMagic == 2)
        #expect(genesisParameters.slotLength == 1)
        #expect(genesisParameters.securityParam == 2160)
        #expect(genesisParameters.slotsPerKesPeriod == 129600)
        #expect(genesisParameters.updateQuorum == 5)
    }

    /// Regression: `cli_protocol_params` is an untyped object, so the generated client returns an
    /// `OpenAPIObjectContainer`. Passing that to `JSONSerialization` used to crash the process
    /// with `NSInvalidArgumentException` ("Invalid top-level type in JSON write").
    @Test("Test protocolParameters")
    func testProtocolParameters() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let protocolParameters = try await chainContext.protocolParameters()

        #expect(protocolParameters.txFeePerByte == 44)
        #expect(protocolParameters.txFeeFixed == 155381)
        #expect(protocolParameters.utxoCostPerByte == 4310)
        #expect(protocolParameters.protocolVersion.major == 10)
        #expect(protocolParameters.costModels.PlutusV1.count == 166)
        #expect(protocolParameters.executionUnitPrices.priceMemory == nonNegative(577, 10_000))
        #expect(protocolParameters.executionUnitPrices.priceSteps == nonNegative(721, 10_000_000))
        #expect(protocolParameters.monetaryExpansion == unit(3, 1000))
        #expect(protocolParameters.minFeeRefScriptCostPerByte == nonNegative(15, 1))
    }

    @Test("Test protocolParameters throws on empty response")
    func testProtocolParametersThrowsOnEmptyResponse() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport(overrides: ["cli_protocol_params": "{}"])
            )
        )

        await #expect(throws: CardanoChainError.self) {
            _ = try await chainContext.protocolParameters()
        }
    }

    @Test("Test protocolParameters throws on malformed response")
    func testProtocolParametersThrowsOnMalformedResponse() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport(
                    overrides: ["cli_protocol_params": #"{"txFeePerByte": "not-a-number"}"#]
                )
            )
        )

        await #expect(throws: CardanoChainError.self) {
            _ = try await chainContext.protocolParameters()
        }
    }

    @Test("Test decodeProtocolParameters reads Koios's typed protocol parameters")
    func testDecodeProtocolParametersFromContainer() throws {
        let params = try JSONDecoder().decode(
            Components.Schemas.CliProtocolParams.self,
            from: Data(KoiosMockResponses.protocolParams.utf8)
        )

        let protocolParameters = try KoiosChainContext.decodeProtocolParameters(from: params)

        #expect(protocolParameters.txFeePerByte == 44)
        #expect(protocolParameters.maxTxSize == 16384)
        #expect(protocolParameters.dRepVotingThresholds.ppGovGroup == unit(3, 4))

        // An empty response has none of the required parameters.
        #expect(throws: CardanoChainError.self) {
            _ = try KoiosChainContext.decodeProtocolParameters(from: Components.Schemas.CliProtocolParams())
        }
    }

    @Test("Test utxos")
    func testUTxOs() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let address = try Address(
            from: .string(
                "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"
            )
        )

        let utxos = try await chainContext.utxos(address: address)

        #expect(utxos.count == 1)
        #expect(
            utxos[0].input.transactionId.payload.toHex
                == "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58"
        )
        #expect(utxos[0].output.amount.coin == 1_000_000)

        let policyId = try ScriptHash(
            from: .string(
                "b0d07d45fe9514f80213f4020e5a61241458be626841cde717cb38a7"
            )
        )
        let assetName = try AssetName(payload: Data(hex: "6574636f696e"))
        #expect(utxos[0].output.amount.multiAsset[policyId]?[assetName] == 50)
    }

    @Test("Test a native reference script is resolved")
    func testNativeReferenceScript() async throws {
        let keyHash = "646d1b3ac94568a422b687db6c47acdf849f1674982ae4f9a494be43"
        // The hash of that `sig` script.
        let scriptHash = "eb44b315526c70154d74f5cf6268f640253c59a2a08d85ee25c8bde4"
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport(
                    overrides: [
                        "address_utxos": """
                            [{
                                "tx_hash": "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58",
                                "tx_index": 0,
                                "address": "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3",
                                "value": "1000000",
                                "epoch_no": 500,
                                "block_height": 123456,
                                "reference_script": {
                                    "hash": "\(scriptHash)",
                                    "size": 30,
                                    "type": "timelock",
                                    "value": {"type": "sig", "keyHash": "\(keyHash)"}
                                },
                                "is_spent": false
                            }]
                            """
                    ]
                )
            )
        )

        let address = try Address(
            from: .string(
                "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3"
            )
        )

        let utxos = try await chainContext.utxos(address: address)

        guard case .nativeScript(let native) = utxos[0].output.script else {
            Issue.record("Expected a native reference script")
            return
        }
        guard case .scriptPubkey(let pubkey) = native else {
            Issue.record("Expected a sig script")
            return
        }
        #expect(pubkey.keyHash.payload.toHex == keyHash)
    }

    @Test("Test utxo(input:)")
    func testUtxoInput() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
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
        #expect(utxo.output.amount.coin == 1_000_000)
        #expect(isSpent == false)
    }

    @Test("Test submitTxCBOR")
    func testSubmitTxCBOR() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let txCBOR =
            "84a70081825820b35a4ba9ef3ce21adcd6879d08553642224304704d206c74d3ffb3e6eed3ca28000d80018182581d60cc30497f4ff962f4c1dca54cceefe39f86f1d7179668009f8eb71e598200a1581cec8b7d1dd0b124e8333d3fa8d818f6eac068231a287554e9ceae490ea24f5365636f6e6454657374746f6b656e1a009896804954657374746f6b656e1a00989680021a000493e00e8009a1581cec8b7d1dd0b124e8333d3fa8d818f6eac068231a287554e9ceae490ea24f5365636f6e6454657374746f6b656e1a009896804954657374746f6b656e1a00989680075820592a2df0e091566969b3044626faa8023dabe6f39c78f33bed9e105e55159221a200828258206443a101bdb948366fc87369336224595d36d8b0eee5602cba8b81a024e584735840846f408dee3b101fda0f0f7ca89e18b724b7ca6266eb29775d3967d6920cae7457accb91def9b77571e15dd2ede38b12cf92496ce7382fa19eb90ab7f73e49008258205797dc2cc919dfec0bb849551ebdf30d96e5cbe0f33f734a87fe826db30f7ef95840bdc771aa7b8c86a8ffcbe1b7a479c68503c8aa0ffde8059443055bf3e54b92f4fca5e0b9ca5bb11ab23b1390bb9ffce414fa398fc0b17f4dc76fe9f7e2c99c09018182018482051a075bcd1582041a075bcd0c8200581c9139e5c0a42f0f2389634c3dd18dc621f5594c5ba825d9a8883c66278200581c835600a2be276a18a4bebf0225d728f090f724f4c0acd591d066fa6ff5d90103a100a11902d1a16b7b706f6c6963795f69647da16d7b706f6c6963795f6e616d657da66b6465736372697074696f6e6a3c6f7074696f6e616c3e65696d6167656a3c72657175697265643e686c6f636174696f6ea367617277656176656a3c6f7074696f6e616c3e6568747470736a3c6f7074696f6e616c3e64697066736a3c72657175697265643e646e616d656a3c72657175697265643e667368613235366a3c72657175697265643e64747970656a3c72657175697265643e"

        let tx = try Transaction.fromCBORHex(txCBOR)

        let txId1 = try await chainContext.submitTx(tx: .transaction(tx))
        let txId2 = try await chainContext.submitTx(tx: .bytes(txCBOR.hexStringToData))
        let txId3 = try await chainContext.submitTx(tx: .string(txCBOR))

        #expect(
            txId1 == "1bf8beed1677524b44903f09a7bb596ffb9d48e368b19293ca834df19ddbb566"
        )
        #expect(
            txId2 == "1bf8beed1677524b44903f09a7bb596ffb9d48e368b19293ca834df19ddbb566"
        )
        #expect(
            txId3 == "1bf8beed1677524b44903f09a7bb596ffb9d48e368b19293ca834df19ddbb566"
        )
    }

    @Test("Test stakeAddressInfo")
    func testStakeAddressInfo() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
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
            stakeAddressInfo[0].rewardAccountBalance == 319_154_618_165
        )
        #expect(
            try stakeAddressInfo[0].stakeDelegation?.id()
                == "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy"
        )
    }

    @Test("Test stakePools")
    func testStakePools() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let pools = try await chainContext.stakePools()

        #expect(pools.count == 3)
        #expect(
            pools.contains(where: {
                (try? $0.id()) == "pool1qqa8tkycj4zck4sy7n8mqr22x5g7tvm8hnp9st95wmuvvtw28th"
            }))
    }

    @Test("Test chainTip")
    func testChainTip() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let tip = try await chainContext.chainTip()

        #expect(tip.block == 123456)
        #expect(tip.epoch == 500)
        #expect(tip.slot == 123_456_789)
        #expect(tip.hash == "abcd1234efgh5678ijkl9012mnop3456qrst7890uvwx1234yzab5678cdef9012")
    }

    /// Koios marks the tip's `block_no` deprecated but its tip schema offers no height field,
    /// so the value is read back through the row's own encoding. A row without the key has an
    /// unknown block number, which is not the same as block zero.
    @Test("Test chainTip reports an absent block number as nil")
    func testChainTipWithoutBlockNumber() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport(
                    overrides: ["tip": #"[{"epoch_no": 500, "abs_slot": 123456789}]"#]
                )
            )
        )

        let tip = try await chainContext.chainTip()

        #expect(tip.block == nil)
        #expect(tip.epoch == 500)
    }

    @Test("Test kesPeriodInfo")
    func testKESPeriodInfo() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let pool = try PoolOperator(
            from: "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy")

        let kesInfo = try await chainContext.kesPeriodInfo(pool: pool, opCert: nil)

        #expect(kesInfo.onChainOpCertCount == 42)
        #expect(kesInfo.nextChainOpCertCount == 43)
        #expect(kesInfo.onDiskOpCertCount == nil)
        #expect(kesInfo.onDiskKESStart == nil)
    }

    @Test("Test kesPeriodInfo throws without pool")
    func testKESPeriodInfoThrowsWithoutPool() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        await #expect(throws: CardanoChainError.self) {
            _ = try await chainContext.kesPeriodInfo(pool: nil, opCert: nil)
        }
    }

    @Test("Test stakePoolInfo")
    func testStakePoolInfo() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let poolId = "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy"
        let poolInfo = try await chainContext.stakePoolInfo(poolId: poolId)
        let poolParams = poolInfo.poolParams

        #expect(poolParams.pledge == 1_000_000_000_000)
        #expect(poolParams.cost == 340_000_000)

        // Relays keep their ports
        let relays = try #require(poolParams.relays)
        #expect(relays.count == 3)
        if case .singleHostAddr(let addr) = relays[0] {
            #expect(addr.port == 3001)
            #expect(addr.ipv4?.address == "203.0.113.7")
        } else {
            Issue.record("Expected a single host address relay")
        }
        if case .singleHostName(let name) = relays[1] {
            #expect(name.port == 6000)
            #expect(name.dnsName == "relay.example.com")
        } else {
            Issue.record("Expected a single host name relay")
        }
        if case .multiHostName(let name) = relays[2] {
            #expect(name.dnsName == "_cardano._tcp.example.com")
        } else {
            Issue.record("Expected a multi host name relay")
        }

        // The metadata document doesn't match the registered hash: tolerated by
        // default, keeping the on-chain url + hash
        let metadata = try #require(poolParams.poolMetadata)
        #expect(metadata.url?.absoluteString == "data:application/json,%7B%7D")
        #expect(metadata.poolMetadataHash?.payload == Data(repeating: 0xab, count: 32))
        #expect(metadata.name == nil)

        // Verify StakePoolInfo fields
        #expect(poolInfo.opcertCounter == 42)
        #expect(poolInfo.activeStake == 1_000_000_000_000)
        #expect(poolInfo.activeSize == Decimal(0.001))
        #expect(poolInfo.livePledge == 1_000_000_000_000)
        #expect(poolInfo.liveStake == 1_000_000_000_000)
    }

    @Test("stakePoolInfo strict mode fails when the metadata doesn't match its hash")
    func testStakePoolInfoStrict() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let poolId = "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy"
        await #expect(throws: (any Error).self) {
            _ = try await chainContext.stakePoolInfo(poolId: poolId, strict: true)
        }
        let lenient = try await chainContext.stakePoolInfo(poolId: poolId, strict: false)
        #expect(lenient.poolParams.poolMetadata?.url != nil)
    }

    @Test("Test treasury")
    func testTreasury() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let treasury = try await chainContext.treasury()

        #expect(treasury == Coin(1_000_000_000_000_000))
    }

    @Test("Test drepInfo")
    func testDRepInfo() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let drepInfo = try await chainContext.drepInfo(
            drep: DRep.fromBech32("drep1kqhhkv66a0egfw7uyz7u8dv7fcvr4ck0c3ad9k9urx3yzhefup0")
        )

        let expectedDRepInfo = DRepInfo(
            active: true,
            drep: try DRep.fromBech32("drep1kqhhkv66a0egfw7uyz7u8dv7fcvr4ck0c3ad9k9urx3yzhefup0"),
            anchor: Anchor(
                anchorUrl: try Url("https://anchor.test"),
                anchorDataHash: AnchorDataHash(
                    payload: Data(
                        hex: "35aeb21ba4be07cf9fda041b635f107ef978238b3fccae9be1b571518ce9d1b7")
                )
            ),
            deposit: Coin(500_000_000),
            stake: Coin(500_000_000),
            expiry: 639,
            status: .registered
        )

        #expect(drepInfo == expectedDRepInfo)
    }

    @Test
    func testGovActionInfo() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let txHash = "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531"
        let govActionID = GovActionID(
            transactionID: TransactionId(payload: Data(hex: txHash)),
            govActionIndex: 0
        )

        let govActionInfo = try await chainContext.govActionInfo(govActionID: govActionID)

        #expect(govActionInfo.govActionId == govActionID)
        #expect(govActionInfo.proposedIn == 100)
        #expect(govActionInfo.expiresAfter == 120)
    }

    @Test("Test committeeMemberInfo")
    func testCommitteeMemberInfo() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let coldCredential = CommitteeColdCredential(
            credential: .scriptHash(
                try ScriptHash(
                    from: .string("1980dbf1ad624b0cb5410359b5ab14d008561994a6c2b6c53fabec00")
                )
            )
        )

        let expectedHotCredential = CommitteeHotCredential(
            credential: .scriptHash(
                try ScriptHash(
                    from: .string("646d1b3ac94568a422b687db6c47acdf849f1674982ae4f9a494be43")
                )
            )
        )

        let memberInfo = try await chainContext.committeeMemberInfo(cold: coldCredential)

        #expect(memberInfo.coldCredential == coldCredential)
        #expect(memberInfo.hotCredential == expectedHotCredential)
        #expect(memberInfo.expiration == 726)
        #expect(memberInfo.status == .active)
    }

    @Test("Test committeeMemberInfo throws when member is missing")
    func testCommitteeMemberInfoThrowsWhenMissing() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let missingCredential = CommitteeColdCredential(
            credential: .scriptHash(
                try ScriptHash(
                    from: .string("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
                )
            )
        )

        await #expect(throws: CardanoChainError.self) {
            _ = try await chainContext.committeeMemberInfo(cold: missingCredential)
        }
    }

    @Test("Test govActionVotes")
    func testGovActionVotes() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let txHash = "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531"
        let govActionID = GovActionID(
            transactionID: TransactionId(payload: Data(hex: txHash)),
            govActionIndex: 0
        )

        let votes = try await chainContext.govActionVotes(govActionID: govActionID)

        #expect(votes.govActionId == govActionID)
        #expect(votes.deposit == Coin(500_000_000))
        #expect(votes.proposedIn == 100)
        #expect(votes.expiresAfter == 120)
        #expect(votes.committeeVotes.count == 1)
        #expect(votes.committeeVotes.first?.vote == .yes)
        #expect(votes.dRepVotes.count == 1)
        #expect(votes.dRepVotes.first?.vote == .abstain)
        #expect(votes.stakePoolVotes.count == 1)
        #expect(votes.stakePoolVotes.first?.vote == .no)
        #expect(votes.anchor?.anchorUrl.absoluteString == "https://example.com")
    }

    @Test("Test govActionsAll")
    func testGovActionsAll() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let all = try await chainContext.govActionsAll()

        #expect(all.count >= 1)
        #expect(
            all.first?.govActionId.transactionID.payload.toHex
                == "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531"
        )
    }

    @Test("Test committeeState")
    func testCommitteeState() async throws {
        let chainContext = try await KoiosChainContext(
            network: .preview,
            client: Client(
                serverURL: try SwiftKoios.Network.preview.url(),
                transport: KoiosMockTransport()
            )
        )

        let state = try await chainContext.committeeState()

        #expect(state.threshold == unit(2, 3))
        #expect(state.members.count == 2)
        // Mocked fixture has one authorized member and one resigned member.
        let hasResigned = state.members.contains { $0.hotCredential == nil }
        let hasAuthorized = state.members.contains { $0.hotCredential != nil }
        #expect(hasResigned)
        #expect(hasAuthorized)
    }
}
