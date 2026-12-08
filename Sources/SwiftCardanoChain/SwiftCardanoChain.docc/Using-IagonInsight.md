# Using IagonInsightChainContext

Query Cardano through Iagon Insight's own API.

## Overview

``IagonInsightChainContext`` reads the chain through Iagon Insight's native `/v1` API with the
generated `SwiftIagonInsightAPI` client. It needs no local node.

Iagon Insight serves mainnet and preprod only. One key works on both networks.

## Creating a Context

```swift
import SwiftCardanoChain

// From IAGON_API_KEY (recommended)
let context = try await IagonInsightChainContext(network: .mainnet)

// Or with the key directly
let context = try await IagonInsightChainContext(apiKey: "iagi_...", network: .preprod)
```

A `.preview` context throws ``CardanoChainError/unsupportedNetwork(_:)``. A missing key throws
before any request is made.

## What Iagon Insight Can and Cannot Answer

Served from Iagon's API:

- Genesis parameters, epoch, era, chain tip and last block slot
- Protocol parameters, including the ledger-ordered Plutus cost models
- Treasury balance
- UTxOs at an address, with inline datums and reference scripts. Each reference script is
  fetched by hash and checked against that hash.
- ``ChainContext/utxo(input:)``, with whether the output is spent
- Transaction CBOR, submission and evaluation
- Stake address information, stake pools and stake pool details
- DRep information, open governance actions and an action's details

Iagon has no route for these, so they throw ``CardanoChainError/notImplemented(_:)``:

- ``ChainContext/govActionVotes(govActionID:)`` and ``ChainContext/govActionsAll()``: Iagon
  lists votes per DRep and per pool, not per action
- ``ChainContext/committeeMemberInfo(cold:)``, ``ChainContext/committeeMemberInfo(hot:)`` and
  ``ChainContext/committeeState()``
- ``ChainContext/drepStakeDistribution()`` and ``ChainContext/spoStakeDistribution()``: Iagon
  gives one DRep's or pool's stake at a time, thousands of requests for a whole distribution
- ``ChainContext/kesPeriodInfo(pool:opCert:)``

Things to know:

- ``ChainContext/govActionInfo(govActionID:)`` reads Iagon's proposal list to find the action
  (Iagon has no route for one), and the action's body from the transaction that proposed it.
  The list gives no epoch the action was proposed in, so ``GovActionInfo/proposedIn`` is `nil`.

- ``ChainContext/utxo(input:)`` takes at least three requests. Iagon reports spending only in
  an address's output history, so the context reads the transaction's outputs, then the
  transaction's slot, then that address's outputs from that slot on.
- Iagon's DRep route gives the anchor URL but not its hash, so ``DRepInfo/anchor`` is `nil`.
- Ratios such as execution prices arrive as JSON numbers. They are turned into exact
  fractions from their shortest decimal text, so `0.0000721` becomes `721/10000000`.

## Caching Behaviour

| Data | Cache lifetime |
|---|---|
| Genesis parameters | For the life of the context |
| Protocol parameters | Per epoch |

## See Also

- <doc:Using-Nexus>
- <doc:Using-Blockfrost-Compatible>
