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
- DRep information, open governance actions, every governance action, and an action's
  details and votes
- The constitutional committee and its members
- DRep and stake pool stake distributions

Nexus has no route for these, so they throw ``CardanoChainError/notImplemented(_:)``:

- ``ChainContext/treasury()``
- ``ChainContext/kesPeriodInfo(pool:opCert:)``

Things to know:

- A governance action's body, deposit, return account and anchor are read from the
  transaction that proposed it, not from Nexus's own description of it.
- Nexus reports a concluded action's status (ratified, enacted, dropped, expired) but not
  the epoch it reached it. The epoch fields stay `nil`, and ``GovActionInfo/reportedStatus``
  carries the status, which ``GovActionInfo/status`` falls back to.
- Votes are one per voter: the latest. Nexus does not list a voter's earlier votes.
- ``ChainContext/govActionsAll()`` makes two requests or more per action, a few hundred
  on mainnet.
- Nexus lists each committee member's hot key hashes without saying whether they are keys or
  scripts, so ``CommitteeStateInfo/Member/hotCredential`` and
  ``CommitteeMemberInfo/hotCredential`` from a cold lookup are `nil`. A member's status comes
  from its term; Nexus does not report resignations.
- ``ChainContext/committeeMemberInfo(hot:)`` finds a member by its current hot key only, the
  last one Nexus lists for it.
- ``ChainContext/drepStakeDistribution()`` leaves out retired DReps and the always-abstain
  and always-no-confidence options, which Nexus's DRep list does not have.
- ``ChainContext/spoStakeDistribution()`` gives each pool's active stake and leaves out pools
  with none. Nexus's pool list holds every pool ever registered, more than 6,000 on mainnet,
  so it takes a page request per 100 pools.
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
