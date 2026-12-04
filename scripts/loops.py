import json, os, sys, time
sys.path.insert(0, os.path.expanduser("~/workspace/reactive-buildathon/scripts"))
from common import w3, send, wait, load_acct, BASE, BASE_ALT, LASNA
from web3 import Web3
from eth_account import Account

ROOT = os.path.expanduser("~/workspace/reactive-buildathon/bidguard")
DEPLOY_PATH = os.path.join(ROOT, "deployment.json")
RESULT_PATH = os.path.join(ROOT, "loops_result.json")
RIVAL_PATH = os.path.expanduser("~/workspace/reactive-buildathon/.wallet-rival.json")
PROXY = "0x476F44b11F5C942c58f4c8E3d0300E5710743585"
SYSTEM = "0x8888888888888888888888888888888888888888"
USER = "0x755A0Cc89D400c1A08B2549c0CF8b72792E8864A"
LOOP_FEE_WEI = 12731200000000000  # 0.0127312 lREACT per loop, BillPilot constant

D = json.load(open(DEPLOY_PATH))
AUCTION = D["contracts"]["AuctionHouse"]["address"]
VAULT = D["contracts"]["BidVault"]["address"]
REACTIVE = D["contracts"]["BidGuardReactive"]["address"]
EXECUTOR = D["contracts"]["BidExecutor"]["address"]
RIVAL = D["rival_wallet"]

acct, addr = load_acct()
assert addr.lower() == USER.lower()
rd = json.load(open(RIVAL_PATH))
rival_acct = Account.from_key(rd["private_key"])
assert rival_acct.address.lower() == RIVAL.lower() == rd["address"].lower()

wb = w3(BASE)
try:
    wb.eth.block_number
except Exception:
    wb = w3(BASE_ALT)
wl = w3(LASNA)
GP = int(wb.eth.gas_price * 2)

def load_abi(name):
    return json.load(open(os.path.join(ROOT, "out", f"{name}.sol", f"{name}.json")))["abi"]

auction = wb.eth.contract(address=AUCTION, abi=load_abi("AuctionHouse"))
vault = wb.eth.contract(address=VAULT, abi=load_abi("BidVault"))
executor = wb.eth.contract(address=EXECUTOR, abi=load_abi("BidExecutor"))
payable_abi = [
    {"inputs":[{"internalType":"address","name":"contract_","type":"address"}],"name":"debt","outputs":[{"internalType":"uint256","name":"debt_","type":"uint256"}],"stateMutability":"view","type":"function"},
    {"inputs":[{"internalType":"address","name":"contract_","type":"address"}],"name":"reserves","outputs":[{"internalType":"uint256","name":"","type":"uint256"}],"stateMutability":"view","type":"function"},
]
proxy = wb.eth.contract(address=PROXY, abi=payable_abi)
system = wl.eth.contract(address=SYSTEM, abi=payable_abi)

result = {"project": "BidGuard", "user": USER, "rival": RIVAL, "loops": []}
checks = []
def check(name, ok, detail=""):
    checks.append({"check": name, "ok": bool(ok), "detail": str(detail)})
    print("CHECK", name, "OK" if ok else "FAIL", detail, flush=True)

def save():
    result["checks"] = checks
    json.dump(result, open(RESULT_PATH, "w"), indent=2, default=str)

def snap(tag):
    s = {
        "highest_bidder": auction.functions.highestBidder().call(),
        "highest_bid_wei": auction.functions.highestBid().call(),
        "bid_count": auction.functions.bidCount().call(),
        "user_pending_returns_wei": auction.functions.pendingReturns(USER).call(),
        "user_budget_wei": vault.functions.balanceOf(USER).call(),
        "user_cap_wei": vault.functions.capOf(USER).call(),
        "executor_debt": proxy.functions.debt(EXECUTOR).call(),
        "executor_reserves": proxy.functions.reserves(EXECUTOR).call(),
        "reactive_debt": system.functions.debt(REACTIVE).call(),
        "reactive_reserves": system.functions.reserves(REACTIVE).call(),
        "reactive_lasna_bal": wl.eth.get_balance(REACTIVE),
        "rival_wallet_wei": wb.eth.get_balance(RIVAL),
    }
    s["reactive_coverage"] = s["reactive_reserves"] + s["reactive_lasna_bal"]
    print(tag, json.dumps({k: (str(v) if isinstance(v, int) else v) for k, v in s.items()}, default=str), flush=True)
    return s

CB_TOPIC = "0x" + wl.keccak(text="CallbackRequested(address,uint256,address)").hex().removeprefix("0x")
PLACED_TOPIC = "0x" + wb.keccak(text="AutoBidPlaced(address,uint256,uint256)").hex().removeprefix("0x")
SKIPPED_TOPIC = "0x" + wb.keccak(text="AutoBidSkipped(address,uint256,uint256,string)").hex().removeprefix("0x")

def run_loop(idx, rival_amount, expect):
    print(f"===== LOOP {idx}: rival bids {rival_amount} wei, expect {expect['kind']} =====", flush=True)
    lasna_before = wl.eth.block_number
    # Rival places the bid from its own wallet.
    data = auction.encode_abi("placeBid", args=[])
    tx = {"to": AUCTION, "value": rival_amount, "gas": 200000, "gasPrice": GP, "chainId": 84532, "data": data}
    h = send(wb, rival_acct, tx)
    r = wait(wb, h)
    assert r.status == 1, f"rival bid tx failed {h}"
    bid_block = r.blockNumber
    bid_ts = wb.eth.get_block(bid_block).timestamp
    print("RIVAL_BID_TX", h, "block", bid_block, "ts", bid_ts, flush=True)
    # Confirm the BidPlaced event is the rival's at this amount.
    ev = None
    for log in r.logs:
        if log.address.lower() == AUCTION.lower():
            try:
                e = auction.events.BidPlaced().process_log(log)
                if e.args.bidder.lower() == RIVAL.lower():
                    ev = e
            except Exception:
                pass
    assert ev is not None and ev.args.amount == rival_amount, "BidPlaced event mismatch"

    loop = {"loop": idx, "rival_bid_tx": h, "rival_amount_wei": str(rival_amount),
            "rival_block": bid_block, "rival_ts": bid_ts, "lasna_from": lasna_before}
    save()

    # Poll for the reactive tx (Lasna) and the callback outcome (Base).
    reactive_hash = None
    outcome = None  # dict(kind, tx, block, ts, args)
    t0 = time.time()
    deadline = t0 + 600
    while time.time() < deadline:
        if reactive_hash is None:
            try:
                logs = wl.eth.get_logs({"address": REACTIVE, "fromBlock": lasna_before, "topics": [CB_TOPIC]})
                for lg in logs:
                    amt = int.from_bytes(lg.data[0:32], "big") if len(lg.data) >= 32 else None
                    if amt == rival_amount:
                        reactive_hash = lg.transactionHash.hex()
                        if not reactive_hash.startswith("0x"):
                            reactive_hash = "0x" + reactive_hash
                        print("REACTIVE_TX", reactive_hash, "lasna block", lg.blockNumber, flush=True)
                        break
            except Exception as e:
                print("lasna poll err", e, flush=True)
        if outcome is None:
            try:
                logs = wb.eth.get_logs({"address": EXECUTOR, "fromBlock": bid_block,
                                        "topics": [[PLACED_TOPIC, SKIPPED_TOPIC]]})
                for lg in logs:
                    is_placed = lg.topics[0].hex().removeprefix("0x") == PLACED_TOPIC.removeprefix("0x")
                    evname = "AutoBidPlaced" if is_placed else "AutoBidSkipped"
                    try:
                        e = getattr(executor.events, evname)().process_log(lg)
                    except Exception:
                        continue
                    if e.args.user.lower() != USER.lower():
                        continue
                    txh = lg.transactionHash.hex()
                    if not txh.startswith("0x"):
                        txh = "0x" + txh
                    ts = wb.eth.get_block(lg.blockNumber).timestamp
                    outcome = {"kind": evname, "tx": txh, "block": lg.blockNumber, "ts": ts,
                               "args": {k: (str(v) if isinstance(v, int) else v) for k, v in e.args.items()}}
                    print("CALLBACK", evname, txh, "block", lg.blockNumber, "ts", ts, dict(outcome["args"]), flush=True)
                    break
            except Exception as e:
                print("base poll err", e, flush=True)
        if reactive_hash and outcome:
            break
        time.sleep(3)

    loop["reactive_tx"] = reactive_hash
    loop["poll_wall_seconds"] = round(time.time() - t0, 1)
    if not outcome:
        loop["error"] = "callback not observed within 600s"
        result["loops"].append(loop)
        save()
        print("LOOP INCOMPLETE", idx, flush=True)
        sys.exit(2)
    loop["callback_tx"] = outcome["tx"]
    loop["callback_block"] = outcome["block"]
    loop["callback_ts"] = outcome["ts"]
    loop["latency_seconds_block_ts"] = outcome["ts"] - bid_ts
    loop["outcome"] = outcome["kind"]
    loop["outcome_args"] = outcome["args"]
    print("LATENCY_SECONDS", loop["latency_seconds_block_ts"], flush=True)

    if expect["kind"] == "AutoBidPlaced":
        check(f"loop {idx}: AutoBidPlaced amount == {expect['amount']}",
              outcome["kind"] == "AutoBidPlaced" and outcome["args"].get("amount") == str(expect["amount"])
              and outcome["args"].get("rivalAmount") == str(rival_amount),
              f"{outcome['args']}")
    else:
        check(f"loop {idx}: AutoBidSkipped nextBid == {expect['nextBid']} reason == {expect['reason']}",
              outcome["kind"] == "AutoBidSkipped" and outcome["args"].get("nextBid") == str(expect["nextBid"])
              and outcome["args"].get("reason") == expect["reason"],
              f"{outcome['args']}")
    check(f"loop {idx}: reactive tx observed", reactive_hash is not None, reactive_hash or "none")
    check(f"loop {idx}: latency <= 10 s", loop["latency_seconds_block_ts"] <= 10, loop["latency_seconds_block_ts"])
    result["loops"].append(loop)
    save()
    return loop

# ================= PREFLIGHT =================
pre = snap("PRE")
result["preflight"] = {k: (str(v) if isinstance(v, int) else v) for k, v in pre.items()}
assert pre["user_budget_wei"] == Web3.to_wei(0.0012, "ether"), f"budget {pre['user_budget_wei']}"
assert pre["user_cap_wei"] == Web3.to_wei(0.0005, "ether"), f"cap {pre['user_cap_wei']}"
assert pre["highest_bid_wei"] == 0 and pre["bid_count"] == 0, "auction must start empty"
assert pre["executor_debt"] == 0 and pre["reactive_debt"] == 0, "debt must start at 0"
assert pre["reactive_coverage"] >= 3 * LOOP_FEE_WEI, f"coverage short {pre['reactive_coverage']}"
assert pre["rival_wallet_wei"] >= Web3.to_wei(0.0009, "ether"), f"rival underfunded {pre['rival_wallet_wei']}"
print("PREFLIGHT PASSED", flush=True)
save()

INC = 50000000000000  # 0.00005 ETH fixed step
run_loop(1, 100000000000000, {"kind": "AutoBidPlaced", "amount": 100000000000000 + INC})
s1 = snap("AFTER_LOOP1")
run_loop(2, 200000000000000, {"kind": "AutoBidPlaced", "amount": 200000000000000 + INC})
s2 = snap("AFTER_LOOP2")
run_loop(3, 500000000000000, {"kind": "AutoBidSkipped", "nextBid": 500000000000000 + INC, "reason": "exceeds cap"})
s3 = snap("AFTER_LOOP3")

# ================= FINAL VERIFICATION =================
check("final: highest bidder is the rival at 0.0005 ETH", s3["highest_bidder"].lower() == RIVAL.lower() and s3["highest_bid_wei"] == 500000000000000, f"{s3['highest_bidder']} {s3['highest_bid_wei']}")
check("final: user budget == 0.0008 ETH (0.0012 - 0.00015 - 0.00025)", s3["user_budget_wei"] == 800000000000000, f"{s3['user_budget_wei']}")
# Pending returns: loop 2 outbid the user's 0.00015 (credit 0.00015) and loop 3
# outbid the user's 0.00025 (credit 0.00025), so the correct total is 0.0004.
check("final: user pending returns == 0.0004 ETH (0.00015 outbid in loop 2 + 0.00025 outbid in loop 3)", s3["user_pending_returns_wei"] == 400000000000000, f"{s3['user_pending_returns_wei']}")
check("final: bid count == 5 (3 rival + 2 auto)", s3["bid_count"] == 5, f"{s3['bid_count']}")
check("final: executor debt == 0", s3["executor_debt"] == 0, f"{s3['executor_debt']}")
check("final: reactive debt == 0", s3["reactive_debt"] == 0, f"{s3['reactive_debt']}")
# Exactly 3 CallbackRequested events total: the guard never fired on its own bids.
lasna_start = result["loops"][0].get("lasna_from", 0)
logs = wl.eth.get_logs({"address": REACTIVE, "fromBlock": lasna_start, "topics": [CB_TOPIC]})
user_topic = "0x" + "0" * 24 + USER[2:].lower()
mine = [lg for lg in logs if len(lg.topics) >= 2 and lg.topics[1].hex().lower().removeprefix("0x") == user_topic.removeprefix("0x")]
check("final: exactly 3 CallbackRequested events (one per rival bid, none for own bids)", len(mine) == 3, f"count={len(mine)}")
result["final"] = {k: (str(v) if isinstance(v, int) else v) for k, v in s3.items()}
result["reactive_fee_total_wei"] = str(pre["reactive_coverage"] - s3["reactive_coverage"])
result["reactive_coverage_after_wei"] = str(s3["reactive_coverage"])
result["executor_reserves_after_wei"] = str(s3["executor_reserves"])
save()

# Merge loops into deployment.json
D["loops"] = result["loops"]
D["final_state"] = result["final"]
json.dump(D, open(DEPLOY_PATH, "w"), indent=2, default=str)
print("RESULT", json.dumps(result, indent=2, default=str), flush=True)
allok = all(c["ok"] for c in checks)
print("LOOPS DONE" if allok else "LOOPS DONE WITH FAILED CHECKS", flush=True)
