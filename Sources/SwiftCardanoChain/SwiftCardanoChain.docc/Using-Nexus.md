# Using NexusChainContext

Query Cardano through the Nexus API by Gero.

## Overview

``NexusChainContext`` reads the chain through Nexus's own API with the generated
`SwiftNexusAPI` client. It needs no local node.

Nexus serves mainnet, preprod and preview from one host. Each key belongs to one network.

## Creating a Context

```swift
import SwiftCardanoChain

// From the network's own variable (recommended):
// NEXUS_API_KEY (mainnet), NEXUS_API_KEY_PREPROD or NEXUS_API_KEY_PREVIEW
let context = try await NexusChainContext(network: .preprod)

// Or with the key directly
let context = try await NexusChainContext(apiKey: "nxs_...", network: .mainnet)
```

Every request names the context's network. If the key is for another network, Nexus refuses
the request with 400 Network Mismatch, so the context never answers for the wrong chain.

## What Nexus Can and Cannot Answer

Served from Nexus's API:

- Genesis parameters, epoch, era, chain tip and last block slot
- Protocol parameters, including the ledger-ordered Plutus cost models
- UTxOs at an address, decoded from the ledger CBOR Nexus sends for each output
- ``ChainContext/utxo(input:)``, with whether the output is spent, in one request
- Transaction CBOR, submission (sent as `application/cbor`) and evaluation
- Stake address information, stake pools and stake pool details
- DRep information and open governance actions

Nexus has no route for these, so they throw ``CardanoChainError/notImplemented(_:)``:

- ``ChainContext/treasury()``
- ``ChainContext/govActionInfo(govActionID:)``, ``ChainContext/govActionVotes(govActionID:)``
  and ``ChainContext/govActionsAll()``
- ``ChainContext/committeeMemberInfo(cold:)``, ``ChainContext/committeeMemberInfo(hot:)`` and
  ``ChainContext/committeeState()``
- ``ChainContext/drepStakeDistribution()`` and ``ChainContext/spoStakeDistribution()``
- ``ChainContext/kesPeriodInfo(pool:opCert:)``

Things to know:

- ``ChainContext/stakePools()`` leaves out retired pools.
- Ratios such as execution prices arrive as JSON numbers. They are turned into exact
  fractions from their shortest decimal text, so `0.0000721` becomes `721/10000000`.

## Caching Behaviour

| Data | Cache lifetime |
|---|---|
| Genesis parameters | For the life of the context |
| Protocol parameters | Per epoch |

## See Also

- <doc:Using-IagonInsight>
- <doc:Using-Blockfrost-Compatible>
