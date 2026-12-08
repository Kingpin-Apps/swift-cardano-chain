# Using Blockfrost-compatible providers

Query Cardano through Demeter, or any server that speaks Blockfrost's API, now that
Blockfrost.io is closing.

## Overview

Blockfrost.io is shutting down: preview closes 2026-12-15, preprod 2026-12-30 and mainnet
2027-01-31. Demeter serves the same API, and has its own context:

```swift
let demeter = try await DemeterChainContext(apiKey: "dmtr_...", network: .preprod) // or DEMETER_API_KEY
```

| Provider | Networks | Not served |
|---|---|---|
| Demeter | mainnet, preprod, preview (one network per key) | mempool, IPFS, webhooks |

Iagon Insight and Nexus are also replacements, through their own APIs rather than Blockfrost's:
see <doc:Using-IagonInsight> and <doc:Using-Nexus>.

To point `BlockFrostChainContext` at any other Blockfrost-compatible server (a self-hosted
Dolos or Yaci Store), pass `basePath`.

## See Also

- <doc:Choosing-a-Hosted-API>
