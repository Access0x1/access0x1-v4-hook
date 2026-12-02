"""An independent mine of script/utils/OneAddress.sol's rule: the first try whose CREATE3 address (through CreateX, sent by the
deployer) ends in the given 14 bits and does not start 0x91. Control: label Mandate, bits 0x28C8 must give try 26212 at 0x0e35...28c8."""
import sys
from Crypto.Hash import keccak

def k(b): return keccak.new(digest_bits=256, data=b).digest()
CREATEX = bytes.fromhex("ba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed")
PROXY_HASH = bytes.fromhex("21c35dbe1b344a2488cf3321d6ce542f8e9f305544ff09e4993a62319a497c1f")
DEPLOYER = bytes.fromhex("A121e1eF31BbF0826aa67dc01e7977e80Af58D73")
NAMESPACE = b"mandate.one-address.v1"

def pad(b): return b + b"\0" * (-len(b) % 32)
def enc(ns, label, n):  # abi.encode(string, string, uint256)
    head = (0x60).to_bytes(32, "big") + (0x60 + 32 + len(pad(ns))).to_bytes(32, "big") + n.to_bytes(32, "big")
    return head + len(ns).to_bytes(32, "big") + pad(ns) + len(label).to_bytes(32, "big") + pad(label)
def salt(label, n):
    tail = int.from_bytes(k(enc(NAMESPACE, label, n)), "big") >> 168
    return ((int.from_bytes(DEPLOYER, "big") << 96) | tail).to_bytes(32, "big")
def create3(s):
    guarded = k(b"\0" * 12 + DEPLOYER + s)
    proxy = k(b"\xff" + CREATEX + guarded + PROXY_HASH)[12:]
    return k(b"\xd6\x94" + proxy + b"\x01")[12:]
def mine(label, bits):
    for n in range(1_000_000):
        a = create3(salt(label.encode(), n))
        if int.from_bytes(a, "big") & 0x3FFF != bits or a[0] == 0x91: continue
        return n, a.hex(), salt(label.encode(), n).hex()
print("control Mandate 0x28C8:", mine("Mandate", 0x28C8)[:2])
print("Access0x1Hook 0x28C0:", mine(sys.argv[1] if len(sys.argv) > 1 else "Access0x1Hook", 0x28C0))
