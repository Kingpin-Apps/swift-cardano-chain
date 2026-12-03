# Using Blockfrost-compatible providers

Query Cardano through Demeter, Iagon Insight or Nexus now that Blockfrost.io is closing.

## Overview

Blockfrost.io is shutting down: preview closes 2026-12-15, preprod 2026-12-30 and mainnet
2027-01-31. These providers serve the same API, and each has its own context:

```swift
let demeter = try await DemeterChainContext(apiKey: "dmtr_...", network: .preprod)   // or DEMETER_API_KEY
let iagon   = try await IagonInsightChainContext(apiKey: "iagi_...", network: .mainnet) // or IAGON_API_KEY
let nexus   = try await NexusChainContext(apiKey: "nxs_...", network: .preview)       // or NEXUS_API_KEY
```

| Provider | Networks | Not served |
|---|---|---|
| Demeter | mainnet, preprod, preview (one network per key) | mempool, IPFS, webhooks |
| Iagon Insight | mainnet, preprod | IPFS; no preview network |
| Nexus | mainnet, preprod, preview (one network per key) | pool history, webhooks; stake accounts come from Nexus's own API |

To point `BlockFrostChainContext` at any other Blockfrost-compatible server (a self-hosted
Dolos or Yaci Store), pass `basePath`.

