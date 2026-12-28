# Using NexusChainContext

Query Cardano through the Nexus API by Gero.

## Overview

``NexusChainContext`` reads the chain through Nexus's own API, using the generated
[SwiftNexusAPI](https://github.com/Kingpin-Apps/swift-nexus-api) client. It needs no node of
your own, and it answers more of ``ChainContext`` than any other hosted API here, including
governance, the constitutional committee and both stake distributions.

Nexus serves mainnet, preprod and preview from one server. Each API key belongs to one network.

## Keys and Networks

Create one Nexus key (`nxs_...`) for each network you use. The context reads the network's own
environment variable unless you pass `apiKey`:

| Network | Environment variable |
|---|---|
| `.mainnet` | `NEXUS_API_KEY` |
| `.preprod` | `NEXUS_API_KEY_PREPROD` |
| `.preview` | `NEXUS_API_KEY_PREVIEW` |

```swift
import SwiftCardanoChain

// From the network's own variable (recommended)
let context = try await NexusChainContext(network: .preprod)

// Or with the key directly
let context = try await NexusChainContext(apiKey: "nxs_...", network: .mainnet)
```

A missing key throws ``CardanoChainError/invalidArgument(_:)`` before any request is made. Any
network other than mainnet, preprod or preview throws
``CardanoChainError/unsupportedNetwork(_:)``.

Every request names the context's network. If the key is for another network, Nexus refuses the
request with `400 Network Mismatch`, so the context never answers for the wrong chain.

To keep keys out of your shell, run through 1Password:

```bash
op run --env-file ~/.secrets.env -- swift run my-tool
```

## What Nexus Can Answer

| Requirement | How it is served |
|---|---|
| Genesis parameters, epoch, era, chain tip, last block slot | Network, epoch and block routes |
| Protocol parameters | Epoch parameters, with the Plutus cost models in ledger order |
| ``ChainContext/utxos(address:)`` | Address UTxOs, 100 per request, each output decoded from its ledger CBOR |
| ``ChainContext/utxo(input:)`` | One request, with whether the output is spent |
| ``ChainContext/transactionCBOR(hash:)`` | Transaction CBOR |
| Submit and evaluate | Sent as `application/cbor` |
| ``ChainContext/stakeAddressInfo(address:)`` | Account information |
| ``ChainContext/stakePools()`` and ``ChainContext/stakePoolInfo(poolId:)`` | Pool list and pool detail |
| ``ChainContext/drepInfo(drep:)`` | DRep detail |
| ``ChainContext/openGovActions()`` | Live proposals |
| ``ChainContext/govActionInfo(govActionID:)`` | The proposal, plus the action body from the transaction that proposed it |
| ``ChainContext/govActionVotes(govActionID:)`` | As above, plus every page of the proposal's votes |
| ``ChainContext/govActionsAll()`` | Every proposal Nexus has indexed, with its votes |
| ``ChainContext/committeeState()`` and both ``ChainContext/committeeMemberInfo(cold:)`` lookups | The committee route |
| ``ChainContext/drepStakeDistribution()`` | Governance DRep search, every page |
| ``ChainContext/spoStakeDistribution()`` | Pool list |

Nexus has no route for these, so they throw ``CardanoChainError/notImplemented(_:)``:

- ``ChainContext/treasury()``
- ``ChainContext/kesPeriodInfo(pool:opCert:)``

## Things to Know

- A governance action's body, deposit, return account and anchor are read from the
  transaction that proposed it, not from Nexus's own description of it.
- Nexus reports a concluded action's status (ratified, enacted, dropped, expired) but not the
  epoch it reached it. The epoch fields stay `nil`. ``GovActionInfo/reportedStatus`` carries
  the status, and ``GovActionInfo/status`` falls back to it.
- Votes are one per voter: the latest. Nexus does not list a voter's earlier votes.
- ``ChainContext/govActionsAll()`` makes two requests or more per action, a few hundred on
  mainnet. If Nexus cannot serve one action's votes, the whole call throws rather than return
  that action with no votes. When Nexus answers but an action cannot be read, it throws
  ``IncompleteListError``, which carries every other action. Since 2026-12-08 this happens on preprod: Nexus answers 503 or 504
  for the votes of `0e6f88b3…#0` at any page size, so `govActionsAll()` fails there until
  Nexus fixes it. ``ChainContext/govActionVotes(govActionID:)`` works for the other preprod actions checked.
- Nexus lists each committee member's hot key hashes without saying whether they are keys or
  scripts. So ``CommitteeStateInfo/Member/hotCredential``, and
  ``CommitteeMemberInfo/hotCredential`` from a cold lookup, are `nil`.
- A member's status comes from its term. Nexus does not report resignations.
- ``ChainContext/committeeMemberInfo(hot:)`` finds a member by its current hot key only, the last
  one Nexus lists for it. That this is the current one is based on one live example.
- ``ChainContext/drepStakeDistribution()`` leaves out retired DReps. It also leaves out the
  always-abstain and always-no-confidence options, because the only Nexus route that has them
  answered 504 every time on preprod.
- ``ChainContext/drepStakeDistribution()`` uses Nexus's governance DRep search, not its DRep
  list. The DRep list is empty on preprod, and on mainnet it uses an undocumented field.
- ``ChainContext/spoStakeDistribution()`` gives each pool's active stake and leaves out pools
  with none. Nexus's pool list holds every pool ever registered, more than 6,000 on mainnet, and
  comes in one reply.
- ``ChainContext/stakePools()`` leaves out retired pools.
- Ratios such as execution prices arrive as JSON numbers. They are turned into exact
  fractions from their shortest decimal text, so `0.0000721` becomes `721/10000000`.
- Lists are read 100 rows per request, to at most 1,000 pages. A longer list is refused, not
  cut short: the context throws ``CardanoChainError/operationError(_:)`` rather than return
  part of it. A list shorter than the total Nexus gives with it throws too. The UTxOs of an
  address have no total: when outputs arrive or are spent while a list of more than 100 is
  read, one can be missing without a sign of it.
- A reply without its amount, balance, status or script flag throws
  ``CardanoChainError/valueError(_:)``, and so does a reply about something else than was asked.

## Not Yet Tested Live

- Preview: no preview key was available.
- Submit: no transaction was submitted (no mainnet submits; preprod needs funded keys).
- Evaluate: it needs a real script transaction. The shape of Nexus's answer comes from its
  spec's description.
- ``ChainContext/govActionsAll()`` on preprod end to end: it stops at the action Nexus cannot
  serve (see above). The slow live test (`PROVIDER_LIVE_SLOW=1`) marks that as a known issue.

## Live Tests

The package's live tests only read; they never submit. They run when the flag and the
network's key are set:

```bash
NEXUS_LIVE_TESTS=1 op run --env-file ~/.secrets.env -- swift test --filter ProviderLiveTests
```

Add `PROVIDER_LIVE_SLOW=1` to also read every preprod governance action with its votes, a few
hundred requests.

## Caching Behaviour

| Data | Cache lifetime |
|---|---|
| Genesis parameters | For the life of the context |
| Protocol parameters | Per epoch (the epoch is checked on each call) |
| Proposing transactions in ``ChainContext/govActionsAll()`` | For that one call |
| Everything else | Not cached |

## See Also

- <doc:Choosing-a-Hosted-API>
- <doc:Using-IagonInsight>
- <doc:Using-Blockfrost-Compatible>
