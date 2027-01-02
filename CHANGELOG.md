## 0.20.3 (2027-01-01)

### Fix

- **deps**: require swift-cardano-core 0.13.1, swift-utxorpc 0.1.3, swift-cardano-utils 0.6.3, swift-cardano-uplc 0.10.1, swift-cardano-network 2.0.1 and swift-ogmios 0.5.1

## 0.20.2 (2026-12-31)

### Fix

- **deps**: require swift-cardano-utils 0.6.1 and resolve the latest packages

## 0.20.1 (2026-12-30)

### Fix

- read the transaction id before sending and name the sender of offline transactions
- guard provider clients and require their audited versions
- give the provider's reason when it refuses a transaction

## 0.20.0 (2026-12-28)

### Fix

- store the UTxOs of an offline transfer file as CBOR
- keep the bytes of inline datums, so their hashes are right
- check the hash of Koios Plutus scripts and refuse free-form replies nested too deep
- follow the committee and query types of the next swift-cardano-network
- read native scripts without their transaction, and do not blame scripts for refused requests
- refuse incomplete and contradictory Nexus replies
- refuse incomplete and contradictory Iagon Insight replies
- read native reference scripts as written and refuse incomplete replies
- keep the hash of unusually encoded Plutus scripts from cardano-cli
- report resignations and unknown vote delegations

## 0.19.3 (2026-12-23)

### Fix

- look up Byron outputs on Iagon
- keep the reference script when looking up one UTxO on Iagon
- evaluate on Demeter and read many reference scripts within its rate limit
- page Koios lists and leave out retired pools
- read native and double-wrapped reference scripts from cardano-cli

## 0.19.2 (2026-12-16)

### Fix

- empty stake info for stake addresses Blockfrost has never seen

## 0.19.1 (2026-12-09)

### Fix

- empty UTxO list for addresses Blockfrost has never seen

## 0.19.0 (2026-12-08)

### Feat

- serve preview through Iagon Insight

## 0.18.0 (2026-12-08)

### Feat

- Nexus governance, committee and stake distributions; Iagon govActionInfo
- Iagon Insight and Nexus contexts on their native APIs
- add Demeter, Iagon Insight and Nexus chain contexts

## 0.17.1 (2026-11-18)

### Fix

- require swift-cardano-uplc 0.8.4

## 0.17.0 (2026-11-07)

### Feat

- add helpers for output quantities, protocol eras, op-cert counters and submitted tx ids

### Fix

- derive the Koios era from the protocol version on every network
- reject Koios output token quantities outside Word64
- throw on failed or unreadable Koios evaluations instead of returning no budgets
- bind the Koios submitted tx id to the submitted CBOR
- throw on a Koios op-cert counter with no successor
- return only the requested output from Koios and Kupo utxo(input:)
- check Kupo datums and native scripts against their hashes
- reject Kupo asset units with no policy id instead of trapping
- write cardano-cli temp files into a private per-call directory
- take the node-socket and UTxO RPC fallback era from the protocol version
- throw on an operational certificate counter with no successor in node-socket and cardano-cli
- derive the UTxO RPC submitted transaction id from the submitted CBOR
- bind UTxO RPC and node-socket utxo lookups to the requested input
- report a UTxO RPC era start epoch that overflows instead of trapping
- stop UTxO RPC SearchUtxos paging on repeated tokens, empty pages and a page cap
- check Yaci native reference scripts against their hash
- reject negative and over-Word64 Yaci output quantities
- bind the Yaci submitted tx id to the submitted transaction
- throw on a Yaci op-cert counter with no successor
- order Yaci certificates by slot, tx index and cert index
- throw when the Yaci stake account endpoint fails instead of reporting unregistered
- throw on Yaci utxo(input:) error statuses instead of reporting not found
- derive the Blockfrost era from the protocol version
- check a Blockfrost native script against the requested script hash
- reject Blockfrost output asset quantities outside Word64
- throw on a Blockfrost evaluation failure instead of returning no units
- bind the Blockfrost submitted tx id to the submitted CBOR
- honour strict in Blockfrost stakePoolInfo(poolId:strict:)
- keep only each voter's latest vote in Blockfrost govActionVotes
- page Blockfrost governance votes, proposals and treasury withdrawals
- page Blockfrost utxos(address:) and throw past the page cap
- throw on an op-cert counter overflow in Blockfrost kesPeriodInfo
- throw when a Blockfrost pool has never minted a block in kesPeriodInfo
- derive the Ogmios era from the protocol version
- derive the Ogmios submitted transaction id from the submitted bytes
- honour strict in Ogmios stakePoolInfo
- throw on an Ogmios op-cert counter with no successor
- return only the Ogmios UTxO for the requested input
- query Ogmios script stake credentials under scripts and bind summaries to the credential
- build Ogmios registered DRep delegations from their hex hash
- check the Ogmios reward account balance fits Int64
- decode Ogmios native reference scripts from their cbor
- read Ogmios inline datums as Plutus data
- bind sub and virtual handle answers to the requested handle
- make the default strict stakePoolInfo throw notImplemented
- throw when local evaluation has a failed redeemer
- bind auxiliary data and vkey witnesses in transaction(hash:)

## 0.16.3 (2026-11-07)

### Fix

- report offline-transfer dates outside the network's slot range

## 0.16.2 (2026-11-06)

### Fix

- honour ttlBuffer in the cardano-cli chain context

## 0.16.1 (2026-11-03)

### Fix

- prefer the wrapped context's complete stake pool list over ReadState

## 0.16.0 (2026-11-03)

### Feat

- answer stakePools() from UTxO RPC ReadState

## 0.15.1 (2026-11-03)

### Fix

- cache chain state for 20 seconds and refresh cardano-cli parameters per epoch

## 0.15.0 (2026-11-03)

### Feat

- evaluate locally when a UTxO RPC server can't
- UTxO RPC v1alpha servers via a wrapped context
- reuse one UTxO RPC connection per context
- UTxO RPC chain context

### Fix

- read Dolos genesis slot length and tip height
- key local evaluation by redeemer tag name
- key evaluation results by redeemer tag

## 0.14.0 (2026-10-30)

### Feat

- report no action body for a proposal that is no longer available
- hold the committee quorum as an exact optional fraction

### Fix

- **cardano-cli**: bound an output's lovelace and quantities to UInt64
- read cardano-cli and Yaci evaluation JSON exactly through ChainJSON
- **node-socket**: throw when the genesis systemStart does not parse
- **cardano-cli**: read a UTxO's inline datum from its CBOR
- throw on malformed enrichment data and keep nil for unavailable data
- **yaci**: decode genesis files exactly with ChainJSON
- read ledger gov-action JSON exactly through a shared ChainJSON
- **yaci**: throw when a DRep's stake cannot be read instead of leaving it out
- read exact ledger values from the API clients
- throw when the slot timeline's genesis cannot be read instead of evaluating without it
- **yaci**: throw when a certificate log or genesis cannot be read instead of guessing
- **node-socket**: drop an unused epoch range check
- throw on an unreadable vote, reference script, proposal or stake instead of skipping it
- **koios**: throw on a missing pool margin instead of reading 0
- **ogmios**: read a proposed parameter update instead of an empty one
- **ogmios**: read guardrails script hashes and refuse a treasury transfer
- **blockfrost**: read a treasury withdrawal's policy hash from its description
- **yaci**: read a parameter change's update instead of an empty one
- read a proposed update's cost models instead of zero-filling them
- carry a governance action's previous action and keep committee removals apart
- **yaci**: read genesis pool relays strictly instead of best-effort
- **yaci**: throw on an invalid genesis pool owner instead of dropping it
- **cardano-cli**: throw on a missing proposal return account instead of using empty bytes
- **blockfrost**: read a new committee instead of inventing one
- throw on an unknown or malformed governance action instead of reading it as info
- read hashes and credentials from a backend as strict hex
- refuse a JSON boolean where a ledger number is expected
- throw on a corrupt anchor or relay instead of dropping it
- **ogmios**: read the reference-script fee parameters
- throw on out-of-range chain values instead of trapping or defaulting
- build against swift-cardano-core 0.10

## 0.13.0 (2026-10-28)

### Feat

- **governance**: list open governance actions without their votes

### Fix

- **koios**: read the current epoch from the tip

## 0.12.0 (2026-09-28)

### Feat

- NodeSocket trait for the node-socket backend without SwiftCardanoUtils

## 0.11.0 (2026-09-26)

### BREAKING CHANGE

- OgmiosChainContext no longer takes kupo:, and KupoClient, KupoMatch and KupoScript are gone. Use KupoChainContext wrapping an OgmiosChainContext instead. Pre-1.0, so a minor bump.

### Feat

- **kupo**: add a Kupo chain context over swift-kupo

### Refactor

- **ogmios**: drop the built-in Kupo option

## 0.10.1 (2026-09-26)

### Fix

- **package**: declare watchOS 10 and visionOS 2 floors its dependencies need

## 0.10.0 (2026-09-26)

### Feat

- **ogmios**: read outputs from a Kupo index
- **chain**: add transaction lookup by hash

### Fix

- **chain**: give local evaluation the slot timeline and redeemer keys

## 0.9.2 (2026-09-24)

## 0.9.1 (2026-09-23)

### Fix

- decode PlutusV3 reference scripts in the cardano-cli backend

## 0.9.0 (2026-09-22)

### Feat

- **yaci**: read pools set up in the Shelley genesis

### Fix

- clear every build warning
- **yaci**: recover stake-pool votes and SRV relays
- **yaci**: read stake registration from the certificate log

## 0.8.0 (2026-09-22)

### Feat

- **yaci**: add Yaci DevKit chain context

### Fix

- **koios,blockfrost**: decode native reference scripts with fromJSON

## 0.7.4 (2026-09-16)

### Fix

- **koios**: tolerate metadata hash mismatch and keep relay ports

## 0.7.3 (2026-09-14)

### Fix

- **koios**: decode protocol parameters via Codable instead of JSONSerialization

## 0.7.2 (2026-09-03)

### Fix

- **koios**: parse UTxO value, assets and inline datum correctly

## 0.7.1 (2026-07-09)

### Fix

- **koios**: tolerate un-delegated stake accounts in stakeAddressInfo

## 0.7.0 (2026-07-08)

### Feat

- trait-gate CLI backends, decouple ogmios client from SwiftCardanoUtils

## 0.6.2 (2026-06-25)

### Fix

- committeeMemberInfo(cold:) supports script-hash members (use --cold-script-hash + scriptHash- key; was key-hash only)

## 0.6.1 (2026-06-25)

### Feat

- add stakePoolInfo(poolId:strict:) — lenient metadata by default, opt-in strict

## 0.6.0 (2026-06-04)

### Feat

- add governance and DRep queries

## 0.5.3 (2026-06-02)

### Fix

- add committeeMemberInfo

## 0.5.2 (2026-06-02)

### Fix

- use computed property for type and era

## 0.5.1 (2026-06-02)

### Fix

- add spacing around info print

## 0.5.0 (2026-05-29)

### Feat

- migrate to CBORCodable

### Fix

- cleanup file
- update packages

## 0.4.2 (2026-05-15)

### Fix

- improve swift version compatibility

## 0.4.1 (2026-05-12)

### Fix

- improve cross platform compatibility

## 0.4.0 (2026-05-09)

### Feat

- add Sendable conformance

## 0.3.4 (2026-05-02)

### Fix

- calculate sync progress

## 0.3.3 (2026-05-01)

### Fix

- add chainTip and optimize evaluateTx

## 0.3.2 (2026-05-01)

### Fix

- add Node Socket chain context

## 0.3.1 (2026-04-10)

### Fix

- use enum tor history action

## 0.3.0 (2026-04-10)

### Feat

- add OfflineTransfer chain context

## 0.2.16 (2026-04-08)

### Fix

- sort cost model keys in Blockfrost and update to latest core

## 0.2.15 (2026-04-07)

### Fix

- make extension public

## 0.2.14 (2026-04-07)

### Fix

- add CardanoChainError.notImplemented

## 0.2.13 (2026-04-06)

### Fix

- add committeeMemberInfo

## 0.2.12 (2026-04-06)

### Fix

- add govActionInfo

## 0.2.11 (2026-04-04)

### Fix

- add drepInfo function
- add query utxo by tx input

## 0.2.9 (2026-03-07)

### Fix

- add metadata fetch

## 0.2.8 (2026-03-06)

### Fix

- add PoolStatus to Stakepool info

## 0.2.7 (2026-03-06)

### Fix

- use StakePoolInfo and PoolOperator

## 0.2.6 (2026-03-03)

### Fix

- update utils

## 0.2.5 (2026-02-19)

### Fix

- update to latest packages

## 0.2.4 (2026-02-18)

### Fix

- add stakePoolInfo

## 0.2.3 (2026-02-17)

### Fix

- set nil as defaults

## 0.2.2 (2026-02-17)

### Fix

- add kesPeriodInfo

## 0.2.1 (2026-02-13)

### Fix

- handle utxo data properly and fix errors

## 0.2.0 (2026-02-12)

### Feat

- add Ogmios chain context

## 0.1.42 (2025-11-12)

### Fix

- add stakePools to Chain Context

## 0.1.41 (2025-11-10)

### Fix

- add epoch to Contexts

## 0.1.40 (2025-11-10)

### Fix

- handle submit tx better

## 0.1.39 (2025-11-05)

### Fix

- make queryTip public

## 0.1.38 (2025-11-05)

### Fix

- add name and String convertible implementation

## 0.1.37 (2025-11-04)

### Fix

- make withRetry public

## 0.1.36 (2025-11-04)

### Fix

- add AddressEra

## 0.1.35 (2025-11-04)

### Fix

- add Codable

## 0.1.34 (2025-11-04)

### Fix

- add AdaHandle Utils and improve AddressInfo

## 0.1.33 (2025-11-02)

### Fix

- use active and active epoch from StakeAddressInfo

## 0.1.32 (2025-11-01)

### Fix

- update dependencies

## 0.1.31 (2025-10-29)

### Fix

- update dependencies

## 0.1.30 (2025-10-28)

### Fix

- update dependencies

## 0.1.29 (2025-10-26)

### Fix

- bump core and utils to latest version

## 0.1.28 (2025-10-24)

### Fix

- update swift koios version

## 0.1.27 (2025-10-24)

### Fix

- add pool_info

## 0.1.26 (2025-10-23)

### Fix

- bump core version

## 0.1.25 (2025-10-23)

### Fix

- update to lates core and utils

## 0.1.24 (2025-10-21)

### Fix

- updates for latest core

## 0.1.23 (2025-10-21)

### Fix

- add Koios chain context and AddressInfo

## 0.1.22 (2025-10-19)

### Fix

- remove RedeemerType from ChainContexts

## 0.1.21 (2025-10-19)

### Fix

- updates for latest core

## 0.1.20 (2025-10-16)

### Fix

- add init from cardano config

## 0.1.19 (2025-10-16)

### Fix

- use shared code core

## 0.1.18 (2025-09-07)

### Fix

- remove incorrect module

## 0.1.17 (2025-09-07)

### Fix

- improve context implementation for better testing

## 0.1.16 (2025-09-06)

### Fix

- update core and improve tests

## 0.1.15 (2025-08-31)

### Fix

- update core to 0.1.31

## 0.1.14 (2025-08-31)

### Fix

- update core to 0.1.30

## 0.1.13 (2025-08-24)

### Fix

- update core

## 0.1.12 (2025-08-24)

### Fix

- update cardano core version

## 0.1.11 (2025-05-04)

### Fix

- update core and refactor

## 0.1.10 (2025-04-25)

### Fix

- lock packages to tagged version

## 0.1.9 (2025-04-24)

### Fix

- update core to latest

## 0.1.8 (2025-04-24)

### Fix

- set macos14

## 0.1.7 (2025-04-24)

### Fix

- update core

## 0.1.6 (2025-04-23)

### Fix

- use latest core

## 0.1.5 (2025-04-23)

### Fix

- update to latest version of core

## 0.1.4 (2025-04-10)

### Fix

- update packages

## 0.1.3 (2025-03-17)

### Fix

- updates to work with latest version of core

## 0.1.2 (2025-03-16)

### Fix

- make protocol public

## 0.1.1 (2025-03-15)

### Fix

- add tests and improve functionality
