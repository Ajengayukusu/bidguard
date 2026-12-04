import json, os, sys, time
sys.path.insert(0, os.path.expanduser("~/workspace/reactive-buildathon/scripts"))
from common import w3, send, wait, BASE, BASE_ALT, LASNA
from web3 import Web3
from eth_account import Account

ROOT = os.path.expanduser("~/workspace/reactive-buildathon/bidguard")
OUT = os.path.join(ROOT, "out")
DEPLOY_PATH = os.path.join(ROOT, "deployment.json")
RIVAL_PATH = os.path.expanduser("~/workspace/reactive-buildathon/.wallet-rival.json")

PROXY = "0x476F44b11F5C942c58f4c8E3d0300E5710743585"
SYSTEM = "0x8888888888888888888888888888888888888888"
FAUCET = "0x2afaFD298b23b62760711756088F75B7409f5967"
USER = "0x755A0Cc89D400c1A08B2549c0CF8b72792E8864A"
LOT_NAME = "Lot 001, Reactive Genesis Badge"
LOT_DURATION = 365 * 24 * 3600

from common import load_acct
acct, addr = load_acct()
assert addr.lower() == USER.lower()

wb = w3(BASE)
try:
    wb.eth.block_number
except Exception:
    wb = w3(BASE_ALT)
wl = w3(LASNA)
GP = int(wb.eth.gas_price * 2)
GP_LASNA = 100_000_000_000  # 100 gwei, Lasna base fee

D = {"project": "BidGuard", "track": "Every Second Counts", "deployer": USER, "contracts": {}}
if os.path.exists(DEPLOY_PATH):
    prev = json.load(open(DEPLOY_PATH))
    if prev.get("contracts"):
        D = prev
        print("RESUME: loaded existing deployment.json with", list(D["contracts"].keys()), flush=True)
def save():
    json.dump(D, open(DEPLOY_PATH, "w"), indent=2, default=str)
    print("SAVED deployment.json", flush=True)

def artifact(name):
    a = json.load(open(os.path.join(OUT, f"{name}.sol", f"{name}.json")))
    return a["abi"], a["bytecode"]["object"]

def send_base(to, data, value=0, gas=300000):
    tx = {"to": to, "value": value, "gas": gas, "gasPrice": GP, "chainId": 84532, "data": data}
    h = send(wb, acct, tx)
    r = wait(wb, h)
    print("BASE_TX", h, "status", r.status, "block", r.blockNumber, "gasUsed", r.gasUsed, flush=True)
    assert r.status == 1, f"base tx failed {h}"
    return h, r

def send_lasna(to, data, value=0, gas=2000000):
    tx = {"to": to, "value": value, "gas": gas, "gasPrice": GP_LASNA, "chainId": 5318007, "data": data}
    h = send(wl, acct, tx)
    r = wait(wl, h)
    print("LASNA_TX", h, "status", r.status, "block", r.blockNumber, "gasUsed", r.gasUsed, flush=True)
    assert r.status == 1, f"lasna tx failed {h}"
    return h, r

def deploy_base(name, args, gas=3000000):
    abi, bc = artifact(name)
    c = wb.eth.contract(abi=abi, bytecode=bc)
    tx = c.constructor(*args).build_transaction({
        "from": addr, "gas": gas, "gasPrice": GP, "chainId": 84532,
        "nonce": wb.eth.get_transaction_count(addr, "pending")})
    h = send(wb, acct, tx)
    r = wait(wb, h)
    print("DEPLOY", name, h, "status", r.status, "contract", r.contractAddress, "gasUsed", r.gasUsed, flush=True)
    assert r.status == 1
    return r.contractAddress, h

def deploy_lasna(name, args, value, gas=1200000):
    abi, bc = artifact(name)
    c = wl.eth.contract(abi=abi, bytecode=bc)
    tx = c.constructor(*args).build_transaction({
        "from": addr, "gas": gas, "gasPrice": GP_LASNA, "chainId": 5318007, "value": value,
        "nonce": wl.eth.get_transaction_count(addr, "pending")})
    h = send(wl, acct, tx)
    r = wait(wl, h)
    print("DEPLOY", name, h, "status", r.status, "contract", r.contractAddress, "gasUsed", r.gasUsed, flush=True)
    assert r.status == 1
    return r.contractAddress, h

payable_abi = [
    {"inputs":[{"internalType":"address","name":"contract_","type":"address"}],"name":"debt","outputs":[{"internalType":"uint256","name":"debt_","type":"uint256"}],"stateMutability":"view","type":"function"},
    {"inputs":[{"internalType":"address","name":"contract_","type":"address"}],"name":"reserves","outputs":[{"internalType":"uint256","name":"","type":"uint256"}],"stateMutability":"view","type":"function"},
    {"inputs":[{"internalType":"address","name":"contract_","type":"address"}],"name":"depositTo","outputs":[],"stateMutability":"payable","type":"function"},
]
proxy = wb.eth.contract(address=PROXY, abi=payable_abi)
system = wl.eth.contract(address=SYSTEM, abi=payable_abi)

# ================= PREFLIGHT =================
base_bal = wb.eth.get_balance(addr)
lasna_bal = wl.eth.get_balance(addr)
print("PREFLIGHT base_eth", base_bal, "lasna_lreact", lasna_bal, flush=True)
# Need ~0.005 ETH on Base (faucet 0.0012 + rival 0.002 + budget 0.0012 + executor
# reserves 0.0005 + gas). The bridge top-up must have landed first.
assert base_bal >= Web3.to_wei(0.0042, "ether"), f"Base balance too low (bridge not landed yet?): {base_bal}"
D["preflight"] = {"base_eth_wei": str(base_bal), "lasna_lreact_wei": str(lasna_bal)}
save()

# ================= STEP A: lREACT faucet =================
TARGET_LREACT = Web3.to_wei(0.19, "ether")
if lasna_bal < TARGET_LREACT:
    faucet_abi = [{"inputs":[{"internalType":"address","name":"_recipient","type":"address"}],"name":"request","outputs":[],"stateMutability":"payable","type":"function"}]
    faucet = wb.eth.contract(address=FAUCET, abi=faucet_abi)
    data = faucet.encode_abi("request", args=[addr])
    h, r = send_base(FAUCET, data, value=Web3.to_wei(0.0006, "ether"), gas=400000)
    D.setdefault("faucet_lreact", {})["topup_tx"] = h
    D["faucet_lreact"]["topup_sent_eth"] = "0.0006"
    save()
    deadline = time.time() + 600
    while time.time() < deadline:
        b = wl.eth.get_balance(addr)
        print("POLL_LASNA_WEI", b, flush=True)
        if b >= TARGET_LREACT:
            break
        time.sleep(15)
    lasna_bal = wl.eth.get_balance(addr)
    print("LASNA_AFTER_FAUCET", lasna_bal, flush=True)
    D["faucet_lreact"]["lasna_balance_after_wei"] = str(lasna_bal)
    save()
assert wl.eth.get_balance(addr) >= Web3.to_wei(0.17, "ether"), "lREACT still short after faucet"

# ================= STEP B: deploy AuctionHouse + BidVault (Base) =================
if "AuctionHouse" in D["contracts"]:
    auction_addr = D["contracts"]["AuctionHouse"]["address"]
    print("SKIP AuctionHouse, already at", auction_addr, flush=True)
else:
    auction_addr, auction_tx = deploy_base("AuctionHouse", [LOT_NAME, LOT_DURATION])
    D["contracts"]["AuctionHouse"] = {"chain": "Base Sepolia", "chainId": 84532, "address": auction_addr, "deploy_tx": auction_tx}
    save()
if "BidVault" in D["contracts"]:
    vault_addr = D["contracts"]["BidVault"]["address"]
    print("SKIP BidVault, already at", vault_addr, flush=True)
else:
    vault_addr, vault_tx = deploy_base("BidVault", [])
    D["contracts"]["BidVault"] = {"chain": "Base Sepolia", "chainId": 84532, "address": vault_addr, "deploy_tx": vault_tx}
    save()

# ================= STEP C: deploy BidGuardReactive (Lasna, 0.05 lREACT value) =================
if "BidGuardReactive" in D["contracts"]:
    reactive_addr = D["contracts"]["BidGuardReactive"]["address"]
    print("SKIP BidGuardReactive, already at", reactive_addr, flush=True)
    reactive_tx = D["contracts"]["BidGuardReactive"]["deploy_tx"]
else:
    reactive_addr, reactive_tx = deploy_lasna("BidGuardReactive", [auction_addr, USER, "0x0000000000000000000000000000000000000000"], Web3.to_wei(0.05, "ether"), gas=1200000)
D["contracts"]["BidGuardReactive"] = {"chain": "Reactive Lasna", "chainId": 5318007, "address": reactive_addr, "deploy_tx": reactive_tx, "constructor_value_lreact": "0.05"}
save()

# ================= STEP D: deploy BidExecutor (Base) =================
if "BidExecutor" in D["contracts"]:
    exec_addr = D["contracts"]["BidExecutor"]["address"]
    print("SKIP BidExecutor, already at", exec_addr, flush=True)
else:
    exec_addr, exec_tx = deploy_base("BidExecutor", [PROXY, reactive_addr, vault_addr, auction_addr])
D["contracts"]["BidExecutor"] = {"chain": "Base Sepolia", "chainId": 84532, "address": exec_addr, "deploy_tx": exec_tx, "callback_proxy": PROXY}
save()

# ================= STEP E: wiring =================
vault_abi, _ = artifact("BidVault")
vault = wb.eth.contract(address=vault_addr, abi=vault_abi)
auction_abi, _ = artifact("AuctionHouse")
auction = wb.eth.contract(address=auction_addr, abi=auction_abi)
reactive_abi, _ = artifact("BidGuardReactive")
reactive = wl.eth.contract(address=reactive_addr, abi=reactive_abi)

D.setdefault("wiring", {})
if vault.functions.executor().call().lower() != exec_addr.lower():
    h, _ = send_base(vault_addr, vault.encode_abi("setExecutor", args=[exec_addr]), gas=200000)
    D["wiring"]["vault_setExecutor_tx"] = h
if auction.functions.bidAgent().call().lower() != vault_addr.lower():
    h, _ = send_base(auction_addr, auction.encode_abi("setBidAgent", args=[vault_addr]), gas=200000)
    D["wiring"]["auction_setBidAgent_tx"] = h
if reactive.functions.executor().call().lower() != exec_addr.lower():
    h, _ = send_lasna(reactive_addr, reactive.encode_abi("setRecipient", args=[exec_addr]), gas=500000)
    D["wiring"]["reactive_setRecipient_tx"] = h
save()
assert vault.functions.executor().call().lower() == exec_addr.lower()
assert auction.functions.bidAgent().call().lower() == vault_addr.lower()
assert reactive.functions.executor().call().lower() == exec_addr.lower()
print("WIRING_VERIFIED", flush=True)

# ================= STEP F: debt funding both sides =================
D.setdefault("funding", {})
if proxy.functions.reserves(exec_addr).call() < Web3.to_wei(0.0004, "ether"):
    h, _ = send_base(PROXY, proxy.encode_abi("depositTo", args=[exec_addr]), value=Web3.to_wei(0.0005, "ether"), gas=300000)
    D["funding"]["executor_depositTo_tx"] = h
    D["funding"]["executor_depositTo_eth"] = "0.0005"
if system.functions.reserves(reactive_addr).call() < Web3.to_wei(0.03, "ether"):
    h, _ = send_lasna(SYSTEM, system.encode_abi("depositTo", args=[reactive_addr]), value=Web3.to_wei(0.04, "ether"), gas=300000)
    D["funding"]["reactive_depositTo_tx"] = h
    D["funding"]["reactive_depositTo_lreact"] = "0.04"
save()
ed = proxy.functions.debt(exec_addr).call(); er = proxy.functions.reserves(exec_addr).call()
rd = system.functions.debt(reactive_addr).call(); rr = system.functions.reserves(reactive_addr).call()
rbal = wl.eth.get_balance(reactive_addr)
print("DEBTS executor", ed, "reactive", rd, "reserves ex", er, "re", rr, "reactive_bal", rbal, flush=True)
assert ed == 0 and rd == 0
D["funding"]["executor_reserves_wei"] = str(er)
D["funding"]["reactive_reserves_wei"] = str(rr)
D["funding"]["reactive_balance_wei"] = str(rbal)
D["funding"]["reactive_coverage_wei"] = str(rr + rbal)
save()

# ================= STEP G: rival wallet (fresh, testnet only) =================
if os.path.exists(RIVAL_PATH):
    rd_ = json.load(open(RIVAL_PATH))
    rival_acct = Account.from_key(rd_["private_key"])
    rival = rival_acct.address
    print("RIVAL_WALLET_EXISTS", rival, flush=True)
else:
    rival_acct = Account.create()
    rival = rival_acct.address
    with open(RIVAL_PATH, "w") as f:
        json.dump({"private_key": rival_acct.key.hex(), "address": rival}, f)
    os.chmod(RIVAL_PATH, 0o600)
    print("RIVAL_WALLET_CREATED", rival, flush=True)
D["rival_wallet"] = rival
if wb.eth.get_balance(rival) < Web3.to_wei(0.0015, "ether"):
    tx = {"to": rival, "value": Web3.to_wei(0.002, "ether"), "gas": 21000, "gasPrice": GP, "chainId": 84532}
    h = send(wb, acct, tx)
    r = wait(wb, h)
    print("RIVAL_FUND_TX", h, "status", r.status, flush=True)
    assert r.status == 1
    D["rival_funding_tx"] = h
    D["rival_funding_eth"] = "0.002"
    save()
print("RIVAL_BALANCE", wb.eth.get_balance(rival), flush=True)

# ================= STEP H: user budget + cap =================
if vault.functions.balanceOf(USER).call() < Web3.to_wei(0.0012, "ether"):
    h, _ = send_base(vault_addr, vault.encode_abi("deposit", args=[]), value=Web3.to_wei(0.0012, "ether"), gas=200000)
    D.setdefault("setup", {})["budget_deposit_tx"] = h
    D["setup"]["budget_deposit_eth"] = "0.0012"
if vault.functions.capOf(USER).call() != Web3.to_wei(0.0005, "ether"):
    h, _ = send_base(vault_addr, vault.encode_abi("setCap", args=[Web3.to_wei(0.0005, "ether")]), gas=200000)
    D.setdefault("setup", {})["setCap_tx"] = h
    D["setup"]["cap_eth"] = "0.0005"
save()
print("USER_BUDGET", vault.functions.balanceOf(USER).call(), "CAP", vault.functions.capOf(USER).call(), flush=True)
print("DEPLOY_DONE", flush=True)
print(json.dumps(D["contracts"], indent=2), flush=True)
