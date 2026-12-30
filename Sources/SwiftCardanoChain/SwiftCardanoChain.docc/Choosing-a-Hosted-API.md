# Choosing a Hosted API

Compare the contexts that read Cardano through a hosted API, with no node of your own.

## Overview

Five contexts read the chain through a hosted API. Blockfrost.io is shutting down (preview
closes 2026-12-15, preprod 2026-12-30 and mainnet 2027-01-31), so new code should pick one of
the other four.

| Context | API | Networks | Key |
|---|---|---|---|
| ``BlockFrostChainContext`` | Blockfrost (closing) | mainnet, preprod, preview | One per network, passed as `projectId` or read from the variable you name |
| ``DemeterChainContext`` | Blockfrost-compatible, served by Dolos | mainnet, preprod, preview | One per network, `DEMETER_API_KEY` |
| ``KoiosChainContext`` | Koios | mainnet, preprod, preview, guildnet, sanchonet | Optional; without one, requests are rate-limited |
| ``IagonInsightChainContext`` | Iagon Insight's own `/v1` API | mainnet, preprod, preview | One key for all three, `IAGON_API_KEY` |
| ``NexusChainContext`` | Nexus's own API | mainnet, preprod, preview | One per network: `NEXUS_API_KEY`, `NEXUS_API_KEY_PREPROD`, `NEXUS_API_KEY_PREVIEW` |

All five answer the core of ``ChainContext``: genesis and protocol parameters, epoch, era,
chain tip, UTxOs, ``ChainContext/utxo(input:)``, transaction CBOR, submit and remote evaluation,
stake addresses, pools, DRep information and open governance actions. They differ on the rest:

| Requirement | BlockFrost | Demeter¹ | Koios | Iagon Insight | Nexus |
|---|:---:|:---:|:---:|:---:|:---:|
| ``ChainContext/treasury()`` | ✓ | ✓ | ✓ | ✓ | |
| ``ChainContext/govActionInfo(govActionID:)`` | ✓ | ✓ | ✓ | ✓² | ✓³ |
| ``ChainContext/govActionVotes(govActionID:)`` | ✓ | ✓ | ✓ | | ✓³ |
| ``ChainContext/govActionsAll()`` | ✓ | ✓ | ✓ | | ✓³ |
| ``ChainContext/committeeState()`` | ✓ | ✓ | ✓ | | ✓⁴ |
| ``ChainContext/committeeMemberInfo(cold:)`` and `(hot:)` | ✓ | ✓ | ✓ | | ✓⁴ |
| ``ChainContext/drepStakeDistribution()`` | | | | | ✓⁵ |
| ``ChainContext/spoStakeDistribution()`` | | | | | ✓⁶ |
| ``ChainContext/kesPeriodInfo(pool:opCert:)`` | ✓ | ✓ | ✓ | | |

A blank cell throws ``CardanoChainError/notImplemented(_:)``.

1. ``DemeterChainContext`` sends every query to Demeter through the same code as
   ``BlockFrostChainContext``. Whether Demeter answers every one of these routes has not been
   checked one by one.
2. ``GovActionInfo/proposedIn`` is `nil`. The action body comes from the transaction that
   proposed it.
3. Concluded actions have their status in ``GovActionInfo/reportedStatus``, without the epoch
   they reached it. Votes are the latest per voter. The action body comes from the transaction
   that proposed it.
4. Hot credentials are `nil`, because Nexus does not say whether a hot key hash is a key or a
   script. A lookup by hot key finds only a member's current hot key. Resignations are not
   reported.
5. No retired DReps, and no always-abstain or always-no-confidence entries.
6. Active stake only. Every pool ever registered is read, more than 6,000 on mainnet, at 100
   per request.

## Which to Pick

- **For the widest coverage, including stake distributions**, use ``NexusChainContext``. You
  need a key for each network. It has no treasury and no KES period information.
- **For treasury and KES information as well as governance**, use ``KoiosChainContext`` or
  ``DemeterChainContext``. Neither gives the stake distributions.
- **For UTxOs with their datums and reference scripts already resolved**, and
  the treasury, ``IagonInsightChainContext`` reads Iagon's own API. It cannot answer per-action
  votes, the committee or the distributions.
- **For other networks**, use ``KoiosChainContext`` for guildnet and sanchonet. Use a
  node-backed context for a local devnet or any network no hosted API serves.
- **For the ledger's own answer** to governance state, stake distributions or the committee,
  use a node: ``OgmiosChainContext``, or `CardanoCliChainContext` / `NodeSocketChainContext`
  with their package traits. Hosted APIs report what they have indexed, which can differ in
  detail, as the footnotes above show.

Every context conforms to ``ChainContext``, so you can change your mind later without changing
the rest of your code. To use more than one, wrap them in your own type that tries one, then
the other, on ``CardanoChainError/notImplemented(_:)``.

## Passing Your Own Client

The client a context makes for itself follows a redirect only on the same scheme, host and
port, so your API key never reaches another server. It also keeps no cache, and cuts a script or datum
that nests more than 64 levels deep out of a reply, so that one hostile output does not block
the rest of a list.

A client you pass in with `client:` has only what you give it. Build it with the
`GuardedTransport` of its package for the redirect rule. That transport refuses a whole reply
that nests more than 128 levels deep.

## See Also

- <doc:Using-Nexus>
- <doc:Using-IagonInsight>
- <doc:Using-Blockfrost-Compatible>
- <doc:Using-BlockFrost>
- <doc:Using-Koios>
