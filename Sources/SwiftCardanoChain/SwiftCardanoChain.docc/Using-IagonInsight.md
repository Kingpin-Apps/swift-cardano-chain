# Using IagonInsightChainContext

Query Cardano through Iagon Insight's own API.

## Overview

``IagonInsightChainContext`` reads the chain through Iagon Insight's native `/v1` API, using the
generated [SwiftIagonInsightAPI](https://github.com/Kingpin-Apps/swift-iagon-insight-api)
client. It needs no node of your own.

Iagon Insight serves mainnet, preprod and preview. One key works on all three.

Iagon also serves a Blockfrost-compatible API. This context does not use it: it reads Iagon's
own API, which gives UTxOs with their datums and reference scripts, and the treasury balance.

## Keys and Networks

| Network | Server | Key |
|---|---|---|
| `.mainnet` | `https://mainnet.insight.iagon.com` | `IAGON_API_KEY` |
| `.preprod` | `https://preprod.insight.iagon.com` | `IAGON_API_KEY` (the same key) |
| `.preview` | `https://preview.insight.iagon.com` | `IAGON_API_KEY` (the same key) |

```swift
import SwiftCardanoChain

// From IAGON_API_KEY (recommended)
let context = try await IagonInsightChainContext(network: .mainnet)

// Or with the key directly
let context = try await IagonInsightChainContext(apiKey: "iagi_...", network: .preprod)

// Or from another variable
let context = try await IagonInsightChainContext(network: .preprod, environmentVariable: "MY_IAGON_KEY")
```

Any other network, such as guildnet or sanchonet, throws
``CardanoChainError/unsupportedNetwork(_:)``. A missing key throws
``CardanoChainError/invalidArgument(_:)``. Both are thrown before any request is made.

To keep the key out of your shell, run through 1Password:

```bash
op run --env-file ~/.secrets.env -- swift run my-tool
```

## What Iagon Insight Can Answer

| Requirement | How it is served |
|---|---|
| Genesis parameters, epoch, era, chain tip, last block slot | Genesis, epoch and block routes |
| Protocol parameters | Epoch parameters, with the Plutus cost models in ledger order |
| ``ChainContext/treasury()`` | The network supply |
| ``ChainContext/utxos(address:)`` | Address UTxOs, 100 per request, with inline datums and reference scripts. Each reference script is checked against its hash |
| ``ChainContext/utxo(input:)`` | At least three requests (see below), with whether the output is spent |
| ``ChainContext/transactionCBOR(hash:)`` | Transaction CBOR |
| Submit and evaluate | The submit and evaluate routes |
| ``ChainContext/stakeAddressInfo(address:)`` | Account information |
| ``ChainContext/stakePools()`` and ``ChainContext/stakePoolInfo(poolId:)`` | Pool list and pool detail |
| ``ChainContext/drepInfo(drep:)`` | DRep detail |
| ``ChainContext/openGovActions()`` | The proposal list |
| ``ChainContext/govActionInfo(govActionID:)`` | The proposal list, plus the action body from the transaction that proposed it |

Iagon has no route for these, so they throw ``CardanoChainError/notImplemented(_:)``:

- ``ChainContext/govActionVotes(govActionID:)`` and ``ChainContext/govActionsAll()``: Iagon
  lists votes per DRep and per pool, not per action.
- ``ChainContext/committeeMemberInfo(cold:)``, ``ChainContext/committeeMemberInfo(hot:)`` and
  ``ChainContext/committeeState()``: Iagon has no committee route.
- ``ChainContext/drepStakeDistribution()`` and ``ChainContext/spoStakeDistribution()``: Iagon
  gives one DRep's or pool's stake at a time, which would take thousands of requests for a whole
  distribution.
- ``ChainContext/kesPeriodInfo(pool:opCert:)``

For those, use ``NexusChainContext`` or a node-backed context. See <doc:Choosing-a-Hosted-API>.

## Things to Know

- ``ChainContext/govActionInfo(govActionID:)`` reads Iagon's proposal list to find the action,
  because Iagon has no route for one action. It reads the action's body from the transaction
  that proposed it. The list gives no epoch the action was proposed in, so
  ``GovActionInfo/proposedIn`` is `nil`. The ratified, enacted, dropped and expired epochs are
  filled. When only the row's status says that an action is over,
  ``GovActionInfo/reportedStatus`` carries it.
- ``ChainContext/utxo(input:)`` takes at least four requests. Iagon reports spending only in an
  address's output history, so the context reads the transaction's outputs, then the
  transaction's slot, then that address's outputs from that slot on. It also reads the
  transaction's CBOR, because the outputs route leaves out reference scripts, and throws when
  the output listed is not the one in the transaction.
- ``ChainContext/utxos(address:)`` reads a list of more than one page as it stood at one slot,
  so outputs that arrive or are spent meanwhile do not disturb it.
- Native reference scripts are read from the transaction that carries them, because Iagon gives
  them only as JSON, which does not keep the bytes their hash covers. When the transaction is
  not served, the JSON is used if it gives the right hash.
- Iagon's DRep route gives the anchor URL but not its hash, so ``DRepInfo/anchor`` is `nil`.
- Ratios such as execution prices arrive as JSON numbers. They are turned into exact
  fractions from their shortest decimal text, so `0.0000721` becomes `721/10000000`.
- Lists are read 100 rows per request, to at most 1,000 pages. A longer list is refused, not
  cut short: the context throws ``CardanoChainError/operationError(_:)`` rather than return
  part of it.
- A reply without its amount, balance, owners or script flag throws
  ``CardanoChainError/valueError(_:)``, and so does a reply about something else than was asked.
- Iagon's schemas were inferred from example responses. The shape of an output's spending
  transaction comes from the spec example and has not been seen live.

## Not Yet Tested Live

- Submit: no transaction was submitted (no mainnet submits; preprod needs funded keys).
- Evaluate: it needs a real script transaction.
- Preprod: the live tests read mainnet and preview only.
- Preview beyond the basics: the live tests read only the tip, the protocol parameters and one
  address's UTxOs there.

## Live Tests

The package's live tests only read; they never submit. They run when the flag and the key are
set:

```bash
IAGON_LIVE_TESTS=1 op run --env-file ~/.secrets.env -- swift test --filter ProviderLiveTests
```

With `NEXUS_LIVE_TESTS=1` and the Nexus mainnet key as well, two more tests check that Iagon and
Nexus agree on mainnet's protocol parameters and on a governance action.

## Caching Behaviour

| Data | Cache lifetime |
|---|---|
| Genesis parameters | For the life of the context |
| Protocol parameters | Per epoch (the epoch is checked on each call) |
| Everything else | Not cached |

## See Also

- <doc:Choosing-a-Hosted-API>
- <doc:Using-Nexus>
- <doc:Using-Blockfrost-Compatible>
