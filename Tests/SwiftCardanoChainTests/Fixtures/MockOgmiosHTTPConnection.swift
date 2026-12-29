import Foundation
import SwiftCardanoCore
import SwiftOgmios

@testable import SwiftCardanoChain

// MARK: - Mock Infrastructure

/// Mock HTTP connection that routes JSON-RPC requests to pre-defined responses.
final class MockOgmiosHTTPConnection: HTTPConnectable, @unchecked Sendable {
    /// Responses that replace the default for a JSON-RPC method.
    let overrides: [String: Data]
    /// The body of `/health`.
    let health: Data

    init(overrides: [String: Data] = [:], health: Data = OgmiosMockData.health) {
        self.overrides = overrides
        self.health = health
    }

    func sendRequest(json: String) async throws -> Data {
        guard let requestData = json.data(using: .utf8),
            let request = try? JSONSerialization.jsonObject(with: requestData) as? [String: Any],
            let method = request["method"] as? String
        else {
            return Data()
        }
        if let override = overrides[method] { return override }

        switch method {
        case "queryLedgerState/epoch":
            return OgmiosMockData.epoch
        case "queryLedgerState/tip":
            return OgmiosMockData.tip
        case "queryNetwork/genesisConfiguration":
            return OgmiosMockData.genesisConfigurationShelley
        case "queryLedgerState/protocolParameters":
            return OgmiosMockData.protocolParameters
        case "queryLedgerState/stakePools":
            return OgmiosMockData.stakePools
        case "queryLedgerState/utxo":
            return OgmiosMockData.utxo
        case "queryLedgerState/rewardAccountSummaries":
            return OgmiosMockData.rewardAccountSummaries
        case "queryLedgerState/operationalCertificates":
            return OgmiosMockData.operationalCertificates
        case "queryLedgerState/stakePoolsPerformances":
            return OgmiosMockData.stakePoolsPerformances
        case "queryLedgerState/constitutionalCommittee":
            return OgmiosMockData.constitutionalCommittee
        case "queryLedgerState/treasuryAndReserves":
            return OgmiosMockData.treasury
        case "queryLedgerState/delegateRepresentatives":
            return OgmiosMockData.drepInfo
        case "queryLedgerState/governanceProposals":
            return OgmiosMockData.governanceProposals
        case "submitTransaction":
            return OgmiosMockData.submitTransaction
        case "evaluateTransaction":
            return OgmiosMockData.evaluateTransaction
        default:
            return Data()
        }
    }

    func get(url: URL) async throws -> Data {
        return health
    }
}

/// Pre-defined mock JSON responses for Ogmios API.
enum OgmiosMockData {

    static let epoch = """
        {
          "result" : 1052,
          "method" : "queryLedgerState/epoch",
          "id" : "5ZrIS",
          "jsonrpc" : "2.0"
        }
        """.data(using: .utf8)!

    static let tip = """
        {
          "method" : "queryLedgerState/tip",
          "jsonrpc" : "2.0",
          "result" : {
            "id" : "4dc5188a99ce636e624ab72104f6f18031dcd849c151ce1c8ef4871b7c3913b9",
            "slot" : 90918798
          },
          "id" : "9mkRM"
        }
        """.data(using: .utf8)!

    static let genesisConfigurationShelley = """
        {"jsonrpc":"2.0","method":"queryNetwork/genesisConfiguration","result":{"era":"shelley","startTime":"2022-10-25T00:00:00Z","networkMagic":2,"network":"testnet","activeSlotsCoefficient":"1/20","securityParameter":432,"epochLength":86400,"slotsPerKesPeriod":129600,"maxKesEvolutions":62,"slotLength":{"milliseconds":1000},"updateQuorum":5,"maxLovelaceSupply":45000000000000000,"initialParameters":{"minFeeCoefficient":44,"minFeeConstant":{"ada":{"lovelace":155381}},"maxBlockBodySize":{"bytes":65536},"maxBlockHeaderSize":{"bytes":1100},"maxTransactionSize":{"bytes":16384},"stakeCredentialDeposit":{"ada":{"lovelace":2000000}},"stakePoolDeposit":{"ada":{"lovelace":500000000}},"stakePoolRetirementEpochBound":18,"desiredNumberOfStakePools":150,"stakePoolPledgeInfluence":"3/10","minStakePoolCost":{"ada":{"lovelace":340000000}},"monetaryExpansion":"3/1000","treasuryExpansion":"1/5","federatedBlockProductionRatio":"1/1","extraEntropy":"neutral","minUtxoDepositConstant":{"ada":{"lovelace":1000000}},"minUtxoDepositCoefficient":0,"version":{"major":6,"minor":0}},"initialDelegates":[],"initialFunds":{},"initialStakePools":{"stakePools":{},"delegators":{}}},"id":"jNkSV"}
        """.data(using: .utf8)!

    static let protocolParameters = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/protocolParameters",
            "result": {
                "minFeeCoefficient": 44,
                "minFeeConstant": {"ada": {"lovelace": 155381}},
                "minFeeReferenceScripts": {"base": 15.0, "range": 25600, "multiplier": 1.2},
                "maxBlockBodySize": {"bytes": 90112},
                "maxBlockHeaderSize": {"bytes": 1100},
                "maxTransactionSize": {"bytes": 16384},
                "maxReferenceScriptsSize": {"bytes": 204800},
                "stakeCredentialDeposit": {"ada": {"lovelace": 2000000}},
                "stakePoolDeposit": {"ada": {"lovelace": 500000000}},
                "stakePoolRetirementEpochBound": 18,
                "desiredNumberOfStakePools": 500,
                "stakePoolPledgeInfluence": "3/10",
                "monetaryExpansion": "3/1000",
                "treasuryExpansion": "1/5",
                "minStakePoolCost": {"ada": {"lovelace": 170000000}},
                "minUtxoDepositConstant": {"ada": {"lovelace": 0}},
                "minUtxoDepositCoefficient": 4310,
                "maxValueSize": {"bytes": 5000},
                "collateralPercentage": 150,
                "maxCollateralInputs": 3,
                "maxExecutionUnitsPerBlock": {"memory": 62000000, "cpu": 20000000000},
                "maxExecutionUnitsPerTransaction": {"memory": 14000000, "cpu": 10000000000},
                "scriptExecutionPrices": {"memory": "577/10000", "cpu": "721/10000000"},
                "plutusCostModels": {
                    "plutus:v1": [100788, 420, 1, 1],
                    "plutus:v2": [100788, 420, 1, 1, 1000],
                    "plutus:v3": [100788, 420, 1, 1, 1000, 173]
                },
                "version": {"major": 10, "minor": 0},
                "governanceActionDeposit": {"ada": {"lovelace": 100000000000}},
                "governanceActionLifetime": 6,
                "delegateRepresentativeDeposit": {"ada": {"lovelace": 500000000}},
                "delegateRepresentativeMaxIdleTime": 20,
                "constitutionalCommitteeMinSize": 7,
                "constitutionalCommitteeMaxTermLength": 146,
                "delegateRepresentativeVotingThresholds": {
                    "noConfidence": "67/100",
                    "constitutionalCommittee": {"default": "2/3", "stateOfNoConfidence": "3/5"},
                    "constitution": "3/4",
                    "hardForkInitiation": "6/10",
                    "protocolParametersUpdate": {
                        "network": "67/100", "economic": "68/100", "technical": "69/100", "governance": "3/4"
                    },
                    "treasuryWithdrawals": "67/100"
                },
                "stakePoolVotingThresholds": {
                    "noConfidence": "51/100",
                    "constitutionalCommittee": {"default": "1/2", "stateOfNoConfidence": "13/25"},
                    "hardForkInitiation": "51/100",
                    "protocolParametersUpdate": {"security": "51/100"}
                }
            },
            "id": null
        }
        """.data(using: .utf8)!

    static let stakePools = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/stakePools",
            "result": {
                "pool1qqa8tkycj4zck4sy7n8mqr22x5g7tvm8hnp9st95wmuvvtw28th": {
                    "id": "pool1qqa8tkycj4zck4sy7n8mqr22x5g7tvm8hnp9st95wmuvvtw28th",
                    "vrfVerificationKeyHash": "44b93933fc9cba358fdc9bab0f9b5762ecf31c5a32fcdfad63ea2ff9bc385f07",
                    "owners": ["1b515807ebb8a99331ddeb20395267e83f29b80716ada5ea37c0a062"],
                    "cost": {"ada": {"lovelace": 340000000}},
                    "margin": "0/1",
                    "pledge": {"ada": {"lovelace": 500000000}},
                    "rewardAccount": "stake_test1upyz3gk6mw5he20apnwfn96cn9rscgvmmsxc9r86dh0k66gswf59n",
                    "metadata": {
                        "url": "https://example.com/pool-metadata.json",
                        "hash": "b5f8f69913ca29e453f2ac9fd0d2a906e2f50f75d14ee78d2afb08cbb5a96294"
                    },
                    "relays": [
                        {
                            "type": "singleHostName",
                            "hostname": "relay.example.com",
                            "port": 3001
                        }
                    ],
                    "stake": {"ada": {"lovelace": 13492420330}}
                },
                "pool1qzq896ke4meh0tn9fl0dcnvtn2rzdz75lk3h8nmsuew8z5uln7r": {
                    "id": "pool1qzq896ke4meh0tn9fl0dcnvtn2rzdz75lk3h8nmsuew8z5uln7r",
                    "vrfVerificationKeyHash": "a63ae2342ab8c541978c1f12f0a2338b78b1486c9c6fcdc5d516df4f08bbd93f",
                    "owners": ["2c234567abb8a99331ddeb20395267e83f29b80716ada5ea37c0a062"],
                    "cost": {"ada": {"lovelace": 170000000}},
                    "margin": "1/100",
                    "pledge": {"ada": {"lovelace": 1000000000}},
                    "rewardAccount": "stake_test1upyz3gk6mw5he20apnwfn96cn9rscgvmmsxc9r86dh0k66gswf59n",
                    "relays": [
                        {
                            "type": "singleHostAddr",
                            "ipv4": "192.168.1.100",
                            "port": 3001
                        }
                    ]
                }
            },
            "id": null
        }
        """.data(using: .utf8)!

    static let utxo = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/utxo",
            "result": [
                {
                    "transaction": {
                        "id": "39a7a284c2a0948189dc45dec670211cd4d72f7b66c5726c08d9b3df11e44d58"
                    },
                    "index": 0,
                    "address": "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3",
                    "value": {
                        "ada": {
                            "lovelace": 5000000
                        }
                    }
                },
                {
                    "transaction": {
                        "id": "b35a4ba9ef3ce21adcd6879d08553642224304704d206c74d3ffb3e6eed3ca28"
                    },
                    "index": 1,
                    "address": "addr_test1qp4kux2v7xcg9urqssdffff5p0axz9e3hcc43zz7pcuyle0e20hkwsu2ndpd9dh9anm4jn76ljdz0evj22stzrw9egxqmza5y3",
                    "value": {
                        "ada": {
                            "lovelace": 2000000
                        }
                    }
                }
            ],
            "id": null
        }
        """.data(using: .utf8)!

    static let rewardAccountSummaries = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/rewardAccountSummaries",
            "result": [
                {
                    "from": "verificationKey",
                    "credential": "f953ef67438a9b42d2b6e5ecf7594fdafc9a27e59252a0b10dc5ca0c",
                    "rewards": {
                        "ada": {
                            "lovelace": 91570554888
                        }
                    },
                    "deposit": {
                        "ada": {
                            "lovelace": 2000000
                        }
                    }
                }
            ],
            "id": null
        }
        """.data(using: .utf8)!

    static let operationalCertificates = """
        {
          "jsonrpc" : "2.0",
          "id" : "4tKK9",
          "method" : "queryLedgerState/operationalCertificates",
          "result" : {
            "pool1ssvpmsymcz8nd6tu3wgdhy93ajw0yrdauh9gp3djxvda5g6nqma" : 0,
            "pool14cwzrv0mtr68kp44t9fn5wplk9ku20g6rv98sxggd3azg60qukm" : 6,
            "pool18ut2jlv66s0dh70pp4za2pu42dg57jynflkj9fexamcfqcsmc5q" : 0
          }
        }
        """.data(using: .utf8)!

    static let stakePoolsPerformances = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/stakePoolsPerformances",
            "result": {
                "desiredNumberOfStakePools": 500,
                "stakePoolPledgeInfluence": "3/10",
                "totalRewardsInEpoch": {"ada": {"lovelace": 13695546392205}},
                "activeStakeInEpoch": {"ada": {"lovelace": 950528788771851}},
                "totalStakeInEpoch": {"ada": {"lovelace": 36069364086442721}},
                "stakePools": {
                    "pool1qqa8tkycj4zck4sy7n8mqr22x5g7tvm8hnp9st95wmuvvtw28th": {
                        "id": "pool1qqa8tkycj4zck4sy7n8mqr22x5g7tvm8hnp9st95wmuvvtw28th",
                        "stake": {"ada": {"lovelace": 13492420330}},
                        "ownerStake": {"ada": {"lovelace": 2497634194}},
                        "approximatePerformance": 0.885,
                        "parameters": {
                            "cost": {"ada": {"lovelace": 340000000}},
                            "margin": "0/1",
                            "pledge": {"ada": {"lovelace": 500000000}}
                        }
                    }
                }
            },
            "id": null
        }
        """.data(using: .utf8)!

    static let constitutionalCommittee = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/constitutionalCommittee",
            "result": {
                "members": [
                    {
                        "from": "script",
                        "id": "1980dbf1ad624b0cb5410359b5ab14d008561994a6c2b6c53fabec00",
                        "delegate": {
                            "status": "authorized",
                            "from": "script",
                            "id": "646d1b3ac94568a422b687db6c47acdf849f1674982ae4f9a494be43"
                        },
                        "status": "active",
                        "mandate": {
                            "epoch": 1200
                        }
                    },
                    {
                        "from": "verificationKey",
                        "id": "13493790d9b03483a1e1e684ea4faf1ee48a58f402574e7f2246f4d4",
                        "delegate": {
                            "status": "authorized",
                            "from": "verificationKey",
                            "id": "68bb0b4276021f82364056aa9f4d38ba5ac59b26c166cbeaa9408746"
                        },
                        "status": "active",
                        "mandate": {
                            "epoch": 1300
                        }
                    },
                    {
                        "from": "script",
                        "id": "349e55f83e9af24813e6cb368df6a80d38951b2a334dfcdf26815558",
                        "delegate": {
                            "status": "resigned",
                            "metadata": {
                                "url": "ipfs://QmfY4Nwea4nmuuRdA2APrtoDNJQhaVVkfRkkZoueZgWcaZ",
                                "hash": "c813570324d6be3185183d7f67944ff530064d5b8cc062bd9e530557b6a45721"
                            }
                        },
                        "status": "active",
                        "mandate": {
                            "epoch": 1200
                        }
                    }
                ],
                "quorum": "2/3"
            },
            "id": null
        }
        """.data(using: .utf8)!

    static let submitTransaction = """
        {
          "jsonrpc": "2.0",
          "method": "submitTransaction",
          "result": {
            "transaction": {
              "id": "f5cd70603aedb09e99c454f56f7afa59ad67c1def54d9022b70b8550a7b60700"
            }
          },
          "id": null
        }
        """.data(using: .utf8)!

    static let evaluateTransaction = """
        {
          "jsonrpc": "2.0",
          "method": "evaluateTransaction",
          "result": [
            {
              "validator": {"purpose": "spend", "index": 1},
              "budget": {"memory": 5236222, "cpu": 1212353}
            },
            {
              "validator": {"purpose": "mint", "index": 0},
              "budget": {"memory": 5000, "cpu": 42}
            },
            {
              "validator": {"purpose": "publish", "index": 0},
              "budget": {"memory": 11, "cpu": 12}
            },
            {
              "validator": {"purpose": "withdraw", "index": 2},
              "budget": {"memory": 21, "cpu": 22}
            },
            {
              "validator": {"purpose": "vote", "index": 0},
              "budget": {"memory": 31, "cpu": 32}
            },
            {
              "validator": {"purpose": "propose", "index": 1},
              "budget": {"memory": 41, "cpu": 42}
            }
          ]
        }
        """.data(using: .utf8)!

    /// The `/health` body of a server that has only just started and knows nothing of its
    /// node yet.
    static let healthAtStart = """
        {
          "startTime": "2025-01-01T00:00:00.000000000Z",
          "currentEra": null,
          "lastKnownTip": "origin",
          "lastTipUpdate": null,
          "metrics": {
            "activeConnections": 0,
            "runtimeStats": {"cpuTime": 0, "currentHeapSize": 0, "gcCpuTime": 0, "maxHeapSize": 0},
            "sessionDurations": {"max": 0, "mean": 0, "min": 0},
            "totalConnections": 0,
            "totalMessages": 0,
            "totalUnrouted": 0
          },
          "connectionStatus": "disconnected",
          "networkSynchronization": null,
          "currentEpoch": null,
          "slotInEpoch": null,
          "version": "v6.13.0",
          "network": null
        }
        """.data(using: .utf8)!

    /// The `/health` body of a server in sync with its node.
    static let health = """
        {
          "startTime": "2025-01-01T00:00:00.000000000Z",
          "currentEra": "conway",
          "lastKnownTip": {
            "slot": 90918798,
            "id": "4dc5188a99ce636e624ab72104f6f18031dcd849c151ce1c8ef4871b7c3913b9",
            "height": 3595887
          },
          "lastTipUpdate": "2025-01-02T00:00:00.000000000Z",
          "metrics": {
            "activeConnections": 1,
            "runtimeStats": {
              "cpuTime": 1000,
              "currentHeapSize": 2000,
              "gcCpuTime": 3000,
              "maxHeapSize": 4000
            },
            "sessionDurations": {"max": 10, "mean": 5.0, "min": 1},
            "totalConnections": 2,
            "totalMessages": 100,
            "totalUnrouted": 0
          },
          "connectionStatus": "connected",
          "networkSynchronization": 1,
          "currentEpoch": 1052,
          "slotInEpoch": 40398,
          "version": "v6.11.0",
          "network": "testnet"
        }
        """.data(using: .utf8)!

    static let treasury = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/treasuryAndReserves",
            "result": {
                "treasury": {
                    "ada": {
                        "lovelace": 1000000000000000
                    }
                },
                "reserves": {
                    "ada": {
                        "lovelace": 1000000000000000
                    }
                }
            },
            "id": null
        }
        """.data(using: .utf8)!

    static let drepInfo = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/delegateRepresentatives",
            "result": [
                {  
                    "type": "registered",
                    "from": "verificationKey",
                    "id": "b02f7b335aebf284bbdc20bdc3b59e4e183ae2cfc47ad2d8bc19a241",
                    "mandate": {
                        "epoch": 639
                    },
                    "deposit": {
                        "ada": {
                            "lovelace": 500000000
                        }
                    },
                    "stake": {
                        "ada": {
                            "lovelace": 500000000
                        }
                    },
                    "metadata": {
                        "url": "https://anchor.test",
                        "hash": "35aeb21ba4be07cf9fda041b635f107ef978238b3fccae9be1b571518ce9d1b7"
                    },
                    "delegators": [
                        {
                            "from": "verificationKey",
                            "credential": "00013300b25f80b87a1fea5d4636c0c9d7664b7730738a3d9f633501"
                        }
                    ]
                },
                {
                    "type": "abstain",
                    "stake": {
                        "ada": {
                            "lovelace": 8803265544870414
                        }
                    }
                },
                {
                    "type": "noConfidence",
                    "stake": {
                        "ada": {
                            "lovelace": 194527627240783
                        }
                    }
                }
            ],
            "id": null
        }
        """.data(using: .utf8)!

    static let governanceProposals = """
        {
            "jsonrpc": "2.0",
            "method": "queryLedgerState/governanceProposals",
            "result": [
                {
                    "proposal": {
                        "transaction": {
                            "id": "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531"
                        },
                        "index": 1
                    },
                    "deposit": {
                        "ada": {
                            "lovelace": 100000000000
                        }
                    },
                    "returnAccount": "stake_test1upyz3gk6mw5he20apnwfn96cn9rscgvmmsxc9r86dh0k66gswf59n",
                    "metadata": {
                        "url": "https://example.com",
                        "hash": "34f05fe67c8f4172ac5e955c20c8204d37a3f5b2561038d199f4f626a32db6cf"
                    },
                    "since": {
                        "epoch": 100
                    },
                    "until": {
                        "epoch": 130
                    },
                    "action": {
                        "type": "information"
                    },
                    "votes": [
                        {
                            "issuer": {
                                "role": "constitutionalCommittee",
                                "from": "script",
                                "id": "2ea7a78eb914d988b9d368ed88906f3bc9fc5421667dea6a366710ec"
                            },
                            "vote": "no"
                        }
                    ]
                }
            ],
            "id": null
        }
        """.data(using: .utf8)!
}

/// Helper to create a mock OgmiosChainContext for testing.
func createMockOgmiosChainContext(
    network: SwiftCardanoCore.Network = .preview, overrides: [String: Data] = [:],
    health: Data = OgmiosMockData.health
) async throws -> OgmiosChainContext {
    let mockConnection = MockOgmiosHTTPConnection(overrides: overrides, health: health)
    let client = try await OgmiosClient(
        host: "localhost",
        port: 1337,
        httpOnly: true,
        httpConnection: mockConnection
    )
    return try await OgmiosChainContext(network: network, client: client)
}
