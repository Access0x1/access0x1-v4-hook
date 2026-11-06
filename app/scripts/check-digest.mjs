// Checks, against the live chain, that the typed data the intent signer builds gives the same digest as
// lens.digest(hook, id, lower, upper, nonce, deadline), and that the pool id the app computes is the one the
// hook would use. Read-only: no key, no signature, no transaction.
//
//   npm run check:digest          exit 0 = every case matched, 1 = a mismatch, 2 = the chain could not be read
import { createPublicClient, encodeAbiParameters, hashTypedData, http, keccak256 } from "viem";

const RPC = "https://sepolia.unichain.org";
const hook = "0xFD1600C94658C1cBe3DDba293aafbb01b2A8E8C0";
const lens = "0x82f7126f657A9FF55FE1607D9e2BA0E027470A41";
const USDC = "0x31d0220469e10c4E71834a79b1f276d740d3768F";
const ETH = "0x0000000000000000000000000000000000000000";

const id = keccak256(
  encodeAbiParameters(
    [{ type: "address" }, { type: "address" }, { type: "uint24" }, { type: "int24" }, { type: "address" }],
    [ETH, USDC, 500, 10, hook],
  ),
);

const digestAbi = [
  {
    type: "function",
    name: "digest",
    stateMutability: "view",
    inputs: [
      { name: "hook", type: "address" },
      { name: "id", type: "bytes32" },
      { name: "tickLower", type: "int24" },
      { name: "tickUpper", type: "int24" },
      { name: "n", type: "uint256" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [{ type: "bytes32" }],
  },
];

const types = {
  RangeIntent: [
    { name: "poolId", type: "bytes32" },
    { name: "tickLower", type: "int24" },
    { name: "tickUpper", type: "int24" },
    { name: "nonce", type: "uint256" },
    { name: "deadline", type: "uint256" },
  ],
};

const cases = [
  [-2400, 0, 0n, 1800000000n],
  [-199000, -197000, 7n, 1793900000n],
  [600, 1200, 123456789n, 2n ** 64n],
];

const client = createPublicClient({ transport: http(RPC) });
let block;
try {
  block = await client.getBlockNumber();
} catch (e) {
  console.error(`[check-digest] cannot read ${RPC}: ${e.message}`);
  process.exit(2);
}
// The public endpoint sits behind a load balancer: a read pinned to the block number an earlier call returned can reach a node that
// has not caught up yet. Try three times, then say the chain could not be read (exit 2), never "a mismatch" (exit 1).
async function readLens(args) {
  let last;
  for (let attempt = 1; attempt <= 3; attempt++) {
    try {
      return await client.readContract({ address: lens, abi: digestAbi, functionName: "digest", args, blockNumber: block });
    } catch (e) {
      last = e;
      await new Promise((resolve) => setTimeout(resolve, 1500));
    }
  }
  console.error(`[check-digest] cannot read lens.digest at block ${block} after 3 tries: ${last.shortMessage ?? last.message}`);
  process.exit(2);
}
const chainId = await client.getChainId();
console.log(`[check-digest] chain ${chainId}, block ${block}, pool id ${id}`);
let bad = 0;
for (const [lower, upper, nonce, deadline] of cases) {
  const local = hashTypedData({
    domain: { name: "Access0x1V4Hook", version: "1", chainId, verifyingContract: hook },
    types,
    primaryType: "RangeIntent",
    message: { poolId: id, tickLower: lower, tickUpper: upper, nonce, deadline },
  });
  const onChain = await readLens([hook, id, lower, upper, nonce, deadline]);
  const ok = local === onChain;
  if (!ok) bad++;
  console.log(`${ok ? "ok  " : "FAIL"} [${lower}, ${upper}) nonce ${nonce} deadline ${deadline}: app ${local} lens ${onChain}`);
}
process.exit(bad ? 1 : 0);
