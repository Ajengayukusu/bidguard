import os, sys, time, json
sys.path.insert(0, os.path.expanduser("~/workspace/reactive-buildathon/scripts"))
from common import load_acct, w3, send, wait, BASE, BASE_ALT
from web3 import Web3

# Bridge 0.008 ETH Ethereum Sepolia -> Base Sepolia for BidGuard operations.
# DipPilot is drawing from the same wallet in parallel; this top-up restores
# headroom for both. Uses the verified L1StandardBridge proxy only.

acct, addr = load_acct()
ws = None
for url in ["https://ethereum-sepolia-rpc.publicnode.com", "https://rpc.sepolia.org", "https://sepolia.drpc.org"]:
    try:
        cand = w3(url)
        cand.eth.block_number
        ws = cand
        print("SEPOLIA_RPC_OK", url, flush=True)
        break
    except Exception as e:
        print("SEPOLIA_RPC_FAIL", url, type(e).__name__, str(e)[:100], flush=True)
if ws is None:
    print("STOP_NO_SEPOLIA_RPC"); sys.exit(3)
wb = w3(BASE)
try:
    wb.eth.block_number
except Exception:
    wb = w3(BASE_ALT)

BRIDGE = "0xfd0Bf71F60660E2f608ed56e1659C450eB113120"  # Base Sepolia L1StandardBridge proxy

code = ws.eth.get_code(BRIDGE)
code_hex = code.hex() if isinstance(code, (bytes, bytearray)) else str(code)
if not code_hex.startswith("0x"):
    code_hex = "0x" + code_hex
if code_hex == "0x" or (len(code_hex) - 2) // 2 == 0:
    print("STOP_BRIDGE_NOT_A_CONTRACT"); sys.exit(3)
print("PRE_SEND_CODE_CHECK_PASS len", (len(code_hex) - 2) // 2, flush=True)

abi = [{"inputs":[{"internalType":"address","name":"_to","type":"address"},{"internalType":"uint32","name":"_minGasLimit","type":"uint32"},{"internalType":"bytes","name":"_extraData","type":"bytes"}],"name":"depositETHTo","outputs":[],"stateMutability":"payable","type":"function"}]
bridge = ws.eth.contract(address=BRIDGE, abi=abi)

base_before = wb.eth.get_balance(addr)
sep_before = ws.eth.get_balance(addr)
print("BASE_BEFORE_WEI", base_before, flush=True)
print("SEP_BEFORE_WEI", sep_before, flush=True)

value = Web3.to_wei(0.008, "ether")
gas_price = int(ws.eth.gas_price * 2)
if sep_before < value + 1000000 * gas_price:
    print("STOP_INSUFFICIENT_SEPOLIA_FOR_BRIDGE"); sys.exit(4)

tx = bridge.functions.depositETHTo(addr, 200000, b"").build_transaction({
    "from": addr, "value": value, "chainId": 11155111,
    "gas": 1000000, "nonce": ws.eth.get_transaction_count(addr, "pending"),
    "gasPrice": gas_price,
})
h = send(ws, acct, tx)
print("BRIDGE_TX", h, flush=True)
r = wait(ws, h, timeout=300)
print("BRIDGE_RECEIPT_STATUS", r.status, "BLOCK", r.blockNumber, "GASUSED", r.gasUsed, flush=True)
if r.status != 1:
    print("BRIDGE_FAILED_ONCHAIN"); sys.exit(1)

out = {"bridge_tx": h, "value_eth": "0.008", "l1_block": r.blockNumber, "gas_used": r.gasUsed}
json.dump(out, open(os.path.expanduser("~/workspace/reactive-buildathon/bidguard/bridge_result.json"), "w"), indent=2)

target = base_before + value - Web3.to_wei(0.00005, "ether")
deadline = time.time() + 30 * 60
credited = False
while time.time() < deadline:
    time.sleep(30)
    try:
        b = wb.eth.get_balance(addr)
    except Exception:
        wb = w3(BASE_ALT); b = wb.eth.get_balance(addr)
    print("POLL_BASE_WEI", b, "DELTA_WEI", b - base_before, flush=True)
    if b >= target:
        credited = True
        break
if not credited:
    print("BRIDGE_TIMEOUT_NO_CREDIT L1_TX", h); sys.exit(2)
print("BRIDGE_CREDITED", flush=True)
print("BASE_AFTER_WEI", wb.eth.get_balance(addr), flush=True)
print("SEP_AFTER_WEI", ws.eth.get_balance(addr), flush=True)
