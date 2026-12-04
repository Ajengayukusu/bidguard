# BidGuard

**A second-fast auction guard on Reactive Network.** Fund a bidding budget once, set a maximum bid once, and BidGuard defends your bid on its own. The moment a rival bid lands, a reactive contract on Reactive Lasna sees the event and a callback places your counter-bid from the pre-funded budget. No bot, no keeper, nothing of yours has to stay online.

Built for the **Every Second Counts** track of the Reactive Omni Buildathon. In the three live loops below, the full round trip from a rival bid on Base Sepolia to BidGuard's answer back on Base Sepolia took **2 seconds, 1 second, and 2 seconds**, measured from block timestamps.

- Live dashboard: https://ajengayukusu.github.io/bidguard/
- A narrated demo video (under 3 minutes) accompanies the DoraHacks submission for this project.

## Why this matters

Auctions are lost in seconds. A bidder who is asleep, offline, or simply slow loses to whoever happens to be watching. The usual fix is a bidding bot on a server, which is a keeper by another name: it can crash, be rate limited, or be switched off. BidGuard moves the watching and the answering into the chain itself. The rule (defend this bid, from this budget, never past this cap) is enforced by contracts, and the restraint is as provable as the speed: when the next bid would break the cap, the guard does not improvise. It records the skip on-chain and stands down.

## How it works

1. **Fund once.** The bidder deposits a budget into `BidVault` and sets a maximum bid cap with `setCap`. That is the only setup.
2. **The auction runs.** `AuctionHouse` on Base Sepolia runs the lot. Every bid must beat the current highest by a fixed step of 0.00005 ETH, and every bid emits a `BidPlaced` event.
3. **The chain watches.** `BidGuardReactive` on Reactive Lasna is subscribed to `BidPlaced` events from the auction. It ignores the guarded bidder's own bids.
4. **The answer lands in seconds.** On a rival bid, the reactive contract requests a callback through the Reactive Network. The official callback proxy delivers it to `BidExecutor` on Base Sepolia, which computes the next bid (rival amount plus the fixed step) and, if it fits the cap and the budget, places it from the budget via `BidVault.placeBidFromBudget`, emitting `AutoBidPlaced`.
5. **Restraint is recorded.** If the next bid would exceed the cap, the executor emits `AutoBidSkipped` with the numbers and the reason instead of bidding. Outbid amounts in the auction accrue as pull-pattern refunds in `AuctionHouse.pendingReturns`, withdrawable by each bidder.

## Contracts

All four contracts are verified on Sourcify with an exact match (creation and runtime).

| Contract | Chain | Address |
|---|---|---|
| AuctionHouse | Base Sepolia (84532) | [0xDeedfc8fC9b3B698a1a3bBc5793C5Bd1fb15fC3C](https://base-sepolia.blockscout.com/address/0xDeedfc8fC9b3B698a1a3bBc5793C5Bd1fb15fC3C) · [Sourcify](https://repo.sourcify.dev/contracts/full_match/84532/0xDeedfc8fC9b3B698a1a3bBc5793C5Bd1fb15fC3C) |
| BidVault | Base Sepolia (84532) | [0x2c444D58E147d37d16FE5Ab8c2ABBC657ECbF168](https://base-sepolia.blockscout.com/address/0x2c444D58E147d37d16FE5Ab8c2ABBC657ECbF168) · [Sourcify](https://repo.sourcify.dev/contracts/full_match/84532/0x2c444D58E147d37d16FE5Ab8c2ABBC657ECbF168) |
| BidGuardReactive | Reactive Lasna (5318007) | [0xb454Cb941D40dc12DAfBdAAb0fA25af7f9C8e991](https://lasna.reactscan.net/address/0xb454Cb941D40dc12DAfBdAAb0fA25af7f9C8e991) · [Sourcify](https://repo.sourcify.dev/contracts/full_match/5318007/0xb454Cb941D40dc12DAfBdAAb0fA25af7f9C8e991) |
| BidExecutor | Base Sepolia (84532) | [0x9Aa3f74a3d492ECFd6C1517DDb51C63c5c27E3a5](https://base-sepolia.blockscout.com/address/0x9Aa3f74a3d492ECFd6C1517DDb51C63c5c27E3a5) · [Sourcify](https://repo.sourcify.dev/contracts/full_match/84532/0x9Aa3f74a3d492ECFd6C1517DDb51C63c5c27E3a5) |

Callback proxy on Base Sepolia (official Reactive Network proxy): `0x476F44b11F5C942c58f4c8E3d0300E5710743585`.

Guarded bidder in the live demo: `0x755A0Cc89D400c1A08B2549c0CF8b72792E8864A`, budget 0.0012 ETH, cap 0.0005 ETH.
Rival bidder in the live demo: `0x9C43b50B3C2e86aC8d50C7D826C4CeeBDAE70BF0` (see demo scoping below).

## Live proof: three loops, 4 Dec 2026

Each loop is the full path: rival bid on Base Sepolia, reaction on Reactive Lasna, callback on Base Sepolia. Latency is the difference between the rival bid's block timestamp and the callback's block timestamp. The machine-readable record is [loops_result.json](loops_result.json); the full build record is [build-log.md](build-log.md).

### Loop 1 · answered in 2 s

Rival bid 0.0001 ETH. BidGuard countered at 0.00015 ETH from the budget (`AutoBidPlaced`).

- Rival bid (Base Sepolia): [0x0c064e61e5f92a445082c1f35bcb7e7f9cd0cf251a55e2efae676765b2aad22a](https://base-sepolia.blockscout.com/tx/0x0c064e61e5f92a445082c1f35bcb7e7f9cd0cf251a55e2efae676765b2aad22a)
- Reactive (Lasna): [0xb3cfa7d9f3eaebcdd97b3f1a380c017dad4f8993dbce408bde75af6f80f8b896](https://lasna.reactscan.net/tx/0xb3cfa7d9f3eaebcdd97b3f1a380c017dad4f8993dbce408bde75af6f80f8b896)
- Callback (Base Sepolia): [0xa21812025e002e809cd38ef9289720b0be0c3dbe8bf4f58243dbcde8a90cc432](https://base-sepolia.blockscout.com/tx/0xa21812025e002e809cd38ef9289720b0be0c3dbe8bf4f58243dbcde8a90cc432)

### Loop 2 · answered in 1 s

Rival bid 0.0002 ETH. BidGuard countered at 0.00025 ETH from the budget (`AutoBidPlaced`).

- Rival bid (Base Sepolia): [0x86e774bffa064d4bcdcb388d256a23ddd5911978343a62d169521b60e0419b93](https://base-sepolia.blockscout.com/tx/0x86e774bffa064d4bcdcb388d256a23ddd5911978343a62d169521b60e0419b93)
- Reactive (Lasna): [0x3f58110e1a42a5a00727720a3707c050d9437a2ad34f18ac8cda00e6662fe453](https://lasna.reactscan.net/tx/0x3f58110e1a42a5a00727720a3707c050d9437a2ad34f18ac8cda00e6662fe453)
- Callback (Base Sepolia): [0x622c0116d8bfaf738eec6f3c1a636769e039348cf07b4f6573a1359eb3293a03](https://base-sepolia.blockscout.com/tx/0x622c0116d8bfaf738eec6f3c1a636769e039348cf07b4f6573a1359eb3293a03)

### Loop 3 · stood down in 2 s

Rival bid 0.0005 ETH. The next bid would have been 0.00055 ETH, over the 0.0005 ETH cap, so the executor recorded `AutoBidSkipped` (reason: exceeds cap) and spent nothing.

- Rival bid (Base Sepolia): [0x7ae8c6bb656b0f8852ed8f48597121d1acdc38ef1e4bbbe6b183837e94b07a34](https://base-sepolia.blockscout.com/tx/0x7ae8c6bb656b0f8852ed8f48597121d1acdc38ef1e4bbbe6b183837e94b07a34)
- Reactive (Lasna): [0xd5ae36b0f2f4b075a10ea54fa1a2c4a083f699a4669468310938bf17bf149f3c](https://lasna.reactscan.net/tx/0xd5ae36b0f2f4b075a10ea54fa1a2c4a083f699a4669468310938bf17bf149f3c)
- Callback (Base Sepolia): [0xc2e71b812b1ab45277a165797744be5a70a748bedd79207a02972a8ee84e6b4a](https://base-sepolia.blockscout.com/tx/0xc2e71b812b1ab45277a165797744be5a70a748bedd79207a02972a8ee84e6b4a)

Final state after the loops, re-read from the chain: highest bid 0.0005 ETH held by the rival, 5 bids in total (3 rival, 2 automatic), guarded budget 0.0008 ETH remaining, 0.0004 ETH of outbid refunds waiting for the guarded bidder in the auction, debt 0 on both the reactive contract and the executor. Exactly 3 `CallbackRequested` events fired on Lasna, one per rival bid: the guard never reacted to its own counter-bids.

## Demo scoping, stated honestly

- **Testnet only.** Everything runs on Base Sepolia and Reactive Lasna with testnet funds. No mainnet assets are involved.
- **One demo auction, one lot.** The lot, "Lot 001, Reactive Genesis Badge", is an on-chain lot record created for this demo. There is no NFT and no real asset behind it.
- **One watched bidder.** `BidGuardReactive` is constructed watching one bidder in this one auction. `AuctionHouse` and `BidVault` are fully multi-user; a production deployment runs one reactive watcher per guarded bidder, the standard per-user pattern on Reactive.
- **The rival is ours.** Rival bids come from a second, separate wallet created by the same builder for this demo, funded with 0.002 ETH of testnet funds. They are real transactions from a different address and a different key, but no third party is involved.
- **Fixed bid step.** The auction uses a fixed increment of 0.00005 ETH rather than percentage bidding. The executor uses the same rule to compute counter-bids.
- **Settlement is unit-tested, not exercised live.** `AuctionHouse.settle()` exists and is covered by tests; the demo auction runs for 365 days, so no settlement transaction is part of the live proof.

## Repository layout

- `src/` · the four contracts (Solidity 0.8.29, Foundry).
- `test/` · 40 Foundry tests across 5 suites, including a full-loop simulation that drives a rival bid through the reactive contract and the callback delivery locally.
- `scripts/` · the Python (web3.py) deployment, funding, and live-loop scripts used for the record above. They read private keys from wallet files that live outside this repository; no keys are committed, and the scripts are published for audit, not as a turnkey deployer.
- `docs/` · the live dashboard (static page, reads the chain at runtime with ethers.js, no build step).
- `deployment.json` · addresses, funding transactions, wiring, and final state.
- `loops_result.json` · the machine-checked record of the three live loops (16 of 16 checks pass).
- `build-log.md` · the full Phase 1 build record, including funding chain and measured Reactive Network costs.

## Run the tests

```bash
forge test
```

Dependencies (forge-std and reactive-lib-omni) are vendored under `lib/`, so the suite runs offline. Expected result: **40 passed, 0 failed** (AuctionHouse 9, BidVault 8, BidExecutor 9, BidGuardReactive 12, full-loop simulation 2).

## License

MIT. See [LICENSE](LICENSE).
