# BidGuard — Build Log (Phase 1: contracts, deployment, live loops)

Date: 4 Dec 2026 · Track: Every Second Counts, Reactive Omni Buildathon (DoraHacks)
Deployer / guarded user (project wallet): `0x755A0Cc89D400c1A08B2549c0CF8b72792E8864A`
Method: web3.py scripts via public RPCs (forge/cast RPC times out in this environment; forge used for compilation and tests only, artifacts from `bidguard/out/`). Machine-readable record: `bidguard/deployment.json`. Raw loop evidence: `bidguard/loops_result.json`.

## What BidGuard is

A second-fast auction guard. The user funds a bidding budget once (`BidVault.deposit`) and sets a maximum bid cap once (`BidVault.setCap`). The auction (`AuctionHouse`) runs on Base Sepolia. The moment a rival bid lands, `BidGuardReactive` on Lasna sees the `BidPlaced` event and a callback makes `BidExecutor` place the user's counter-bid from the pre-funded budget. No bot, no keeper, nothing to keep online. When the next required bid would exceed the cap, the executor records the skip on-chain instead (`AutoBidSkipped`), so the restraint is as provable as the speed.

Bid rule (documented choice): fixed step. Every new bid must be at least `highestBid + MIN_INCREMENT`, `MIN_INCREMENT = 0.00005 ETH`, enforced identically by the auction and used by the executor to compute the counter-bid.

## Demo scoping, stated honestly

- One demo auction, one lot: "Lot 001, Reactive Genesis Badge", an on-chain lot record. There is no NFT and no real asset; the lot is a demonstration prop.
- One guarded user: the project wallet. `BidGuardReactive` is constructed watching that one user in that one auction. `BidVault` and `AuctionHouse` are fully multi-user; a production deployment runs one reactive watcher per guarded user, the standard per-user pattern on Reactive.
- The rival bidder is a second, separate wallet created for this demo (`.wallet-rival.json`, testnet only), funded with 0.002 ETH from the project wallet. Rival bids are real transactions from a different address, signed by a different key.
- Outbid refunds use the pull pattern: outbid amounts accrue in `AuctionHouse.pendingReturns` (including for the guarded user) and are withdrawn by the bidder there. The user's BidVault budget is only spent, never auto-refilled by refunds.
- `AuctionHouse.settle()` exists and is unit-tested, but the demo auction runs for 365 days, so settlement is not exercised live.

## Contracts (all Sourcify exact_match, creation + runtime)

| Contract | Chain | Address | Deploy tx |
|---|---|---|---|
| AuctionHouse | Base Sepolia (84532) | `0xDeedfc8fC9b3B698a1a3bBc5793C5Bd1fb15fC3C` | `0x1240cc7874b928fbcb8dd145a396613fd87302366630e54e5342a5cd52cf2ddc` |
| BidVault | Base Sepolia (84532) | `0x2c444D58E147d37d16FE5Ab8c2ABBC657ECbF168` | `0xa930d28928ccfe531eb78858a17a2b36eba4ffe6dffcfe152e214deabe69a994` |
| BidGuardReactive | Reactive Lasna (5318007) | `0xb454Cb941D40dc12DAfBdAAb0fA25af7f9C8e991` | `0xe7a6fa39a7c79cde3c35686b662266173949d11bafe8468265349be7b7f0f856` |
| BidExecutor | Base Sepolia (84532) | `0x9Aa3f74a3d492ECFd6C1517DDb51C63c5c27E3a5` | `0xff9d386e2b95da51adb2a6812a6b6d38a334040e85321d09e9f79555bb86140b` |

Sourcify (API v2, checked 4 Dec 2026): all four `exact_match` for both creation and runtime code. Job IDs: BidVault `4b08c2d3-d8cd-42f2-bdac-3f562881cfd2`, AuctionHouse `96ad24f1-3412-46f9-95c5-e4ad521b8737`, BidExecutor `b4620ba4-828c-4042-beba-13374151c581`, BidGuardReactive `5b7a217d-a544-43ad-ad4b-250f780e275e`.

## Tests

`forge test`: **40 passed, 0 failed** across 5 suites (AuctionHouse 9, BidVault 8, BidExecutor 9, BidGuardReactive 12, full-loop simulation 2). The full-loop simulation drives the entire path locally (rival bid, recorded log, `react()` via the etched mock system contract, payload sender injection, proxy delivery, counter-bid) including the cap skip and the proof that the user's own auto-bid never re-triggers the guard.

## Funding chain (all testnet)

- Bridge: 0.008 ETH Ethereum Sepolia to Base Sepolia via the verified L1StandardBridge proxy `0xfd0Bf71F60660E2f608ed56e1659C450eB113120` (code length re-checked pre-send: 2,472 bytes). L1 tx `0x2848065c0d02a74d10ee088d1dbe4a6f9aed3fba0d6ade0250aae16154cade73`, credited on Base Sepolia after about 20 minutes. This top-up also restored headroom for the parallel DipPilot build drawing on the same project wallet.
- lREACT faucet (Base Sepolia `0x2afaFD298b23b62760711756088F75B7409f5967`, `request(address)`): 0.0012 ETH, tx `0x65a943406729e2eb94322ce7ba740c7b58a9a3b1c5a6db0a81cca121f98c7a70`, returned 0.12 lREACT; plus a 0.0006 ETH top-up request during the resumed deploy run. No Coinbase/CDP used anywhere.
- Reactive funding: constructor value 0.05 lREACT + `SYSTEM.depositTo(reactive)` 0.04 lREACT (tx `0x0ebbd00dbffa607eadf7283b21cc55b41bf0e668ea9f504e07bd57d778fcaacc`), coverage 0.09 lREACT at loop start.
- Executor funding: callback proxy `depositTo(executor)` 0.0005 ETH (tx `0x194ac4c734fb94dc36a05d3c750854a7ad28f573af405be7fab2f2c0eabde21f`).
- One deployment hiccup, no funds lost: the first BidGuardReactive deploy attempt was rejected pre-broadcast by the Lasna RPC (`insufficient funds for gas * price + value`) because the script's 3,000,000 gas limit priced the tx above the wallet balance. The deploy script was made resumable and the gas limit set to 1,200,000; AuctionHouse and BidVault (already deployed) were reused, not redeployed.

## Live loops (4 Dec 2026, block-timestamp latencies)

Setup: user budget 0.0012 ETH, cap 0.0005 ETH. Rival wallet `0x9C43b50B3C2e86aC8d50C7D826C4CeeBDAE70BF0`.

| Loop | Rival bid tx | Reactive tx (Lasna) | Callback tx (Base) | Outcome | Latency |
|---|---|---|---|---|---|
| 1 | `0x0c064e61e5f92a445082c1f35bcb7e7f9cd0cf251a55e2efae676765b2aad22a` (0.0001 ETH) | `0xb3cfa7d9f3eaebcdd97b3f1a380c017dad4f8993dbce408bde75af6f80f8b896` | `0xa21812025e002e809cd38ef9289720b0be0c3dbe8bf4f58243dbcde8a90cc432` | AutoBidPlaced 0.00015 ETH | **2 s** |
| 2 | `0x86e774bffa064d4bcdcb388d256a23ddd5911978343a62d169521b60e0419b93` (0.0002 ETH) | `0x3f58110e1a42a5a00727720a3707c050d9437a2ad34f18ac8cda00e6662fe453` | `0x622c0116d8bfaf738eec6f3c1a636769e039348cf07b4f6573a1359eb3293a03` | AutoBidPlaced 0.00025 ETH | **1 s** |
| 3 | `0x7ae8c6bb656b0f8852ed8f48597121d1acdc38ef1e4bbbe6b183837e94b07a34` (0.0005 ETH) | `0xd5ae36b0f2f4b075a10ea54fa1a2c4a083f699a4669468310938bf17bf149f3c` | `0xc2e71b812b1ab45277a165797744be5a70a748bedd79207a02972a8ee84e6b4a` | AutoBidSkipped (next 0.00055 over cap 0.0005) | **2 s** |

The machine record for all three loops is `loops_result.json`; every hash in this table was verified against it programmatically.

Verification highlights (16/16 checks in `loops_result.json`):
- Exactly 3 `CallbackRequested` events on Lasna, one per rival bid: the guard never fired on its own counter-bids.
- Final auction state: highest bidder is the rival at 0.0005 ETH, 5 bids total (3 rival + 2 automatic).
- User budget after: 0.0008 ETH (0.0012 minus 0.00015 minus 0.00025; the skipped loop spent nothing).
- User pending returns in the auction: 0.0004 ETH (0.00015 outbid in loop 2, 0.00025 outbid in loop 3), withdrawable via `withdrawReturns()`.
- One check in the first loop run was recorded as failed and then corrected: it expected pending returns of 0.00015 ETH, forgetting that loop 3 also outbid the user's 0.00025 counter-bid. The on-chain value 0.0004 ETH was correct; the expectation was wrong, and the record in `loops_result.json` now says so explicitly.

## Final state (independently re-read after the loops)

- Debt: reactive 0, executor 0.
- Reactive coverage: 0.0293787 lREACT (reserves 0, contract balance 0.0293787). Measured Lasna cost for BidGuard: 0.0606213 lREACT across 3 loops, about 0.0202 per loop, higher than BillPilot's 0.0127312 per loop on the same network; recorded as measured, cause not investigated in this phase.
- Executor reserves: 0.000497284246627889 ETH.
- All four contracts have non-empty bytecode at the addresses above.

## Not in this phase

Dashboard, demo video, GitHub repo, and the DoraHacks BUIDL are Phase 2 and were deliberately not started here. BillPilot and DipPilot assets were not touched; the only shared resource used was the project wallet's funds, topped up via the bridge above before spending.
