// Builds TEST standing orders for a simulation. Each holder is a throwaway key generated here, in memory,
// for this one run: never a real key, never printed, never stored. What is printed (the orders and their
// signatures) is public data by nature. These holders hold no shares, so even a due order's eth_call
// reverts: the point is to exercise the read, the decision and the call, not to move anything.
//
//   bun sim/make-test-orders.ts <chainId> <hook> <currency0> <currency1> <fee> <tickSpacing>
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts';
import type { Address } from 'viem';
import { EXIT_BELOW, MAX_SQRT_PRICE, MIN_SQRT_PRICE, type Order, orderTypedData } from '../orders';

const [chainId, hook, c0, c1, fee, spacing] = process.argv.slice(2);
if (!spacing) throw new Error('usage: bun sim/make-test-orders.ts <chainId> <hook> <currency0> <currency1> <fee> <tickSpacing>');
const chain = { chainId: Number(chainId), hook: hook as Address };
const key = { currency0: c0 as Address, currency1: c1 as Address, fee: Number(fee), tickSpacing: Number(spacing), hooks: hook as Address };
const a = privateKeyToAccount(generatePrivateKey());
const b = privateKeyToAccount(generatePrivateKey());

const base = (owner: Address): Order => ({ key, owner, kind: EXIT_BELOW, trigger: 0n, shares: 1000n, min0: 0n, min1: 0n, tipBps: 10, epoch: 0n, deadline: 2_000_000_000n });
const rows: Array<[string, Order, typeof a]> = [
  ['due by price (trigger at the top of the range)', { ...base(a.address), trigger: MAX_SQRT_PRICE - 1n }, a],
  ['not due (trigger at the bottom of the range)', { ...base(a.address), trigger: MIN_SQRT_PRICE }, a],
  ['wrong signer (signed by another throwaway key)', { ...base(a.address), trigger: MAX_SQRT_PRICE - 1n, shares: 7n }, b],
  ['expired (deadline 1)', { ...base(a.address), trigger: MAX_SQRT_PRICE - 1n, deadline: 1n }, a],
];
const out = [];
for (const [note, o, signer] of rows) {
  const signature = await signer.signTypedData(orderTypedData(chain, o));
  out.push({
    note,
    key: o.key, owner: o.owner, kind: o.kind, trigger: o.trigger.toString(), shares: o.shares.toString(),
    min0: o.min0.toString(), min1: o.min1.toString(), tipBps: o.tipBps, epoch: o.epoch.toString(),
    deadline: o.deadline.toString(), signature,
  });
}
console.log(JSON.stringify(out, null, 2));
