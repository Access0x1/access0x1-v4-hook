// The exit runner's decision, tested before orders.ts was written. Every row mirrors a check of
// Standing.check in src/libraries/Standing.sol, in the contract's order. Orders are signed with a throwaway
// key generated for this test run (never a real key, never stored).
import { describe, expect, test } from 'bun:test';
import { decodeFunctionData, encodeAbiParameters, keccak256, type Hex } from 'viem';
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts';
import {
  EXIT_ABOVE,
  EXIT_BELOW,
  MAX_SQRT_PRICE,
  type Chain,
  type PoolKey,
  type SignedOrder,
  decide,
  decodeRevert,
  mandateAbi,
  orderDigest,
  orderTypedData,
  poolIdOf,
  runOrderCall,
  verifySigner,
} from './orders';

const HOOK = '0x93cF29D3B67b89382a2E92585E3B1D10b543a8c8' as const;
const CHAIN: Chain = { chainId: 1301, hook: HOOK };
const KEY: PoolKey = {
  currency0: '0x0000000000000000000000000000000000000000',
  currency1: '0x31d0220469e10c4E71834a79b1f276d740d3768F',
  fee: 0x800000,
  tickSpacing: 20,
  hooks: HOOK,
};

const holder = privateKeyToAccount(generatePrivateKey());
const stranger = privateKeyToAccount(generatePrivateKey());

const unsigned = {
  key: KEY,
  owner: holder.address,
  kind: EXIT_BELOW,
  trigger: 3_000_000_000_000_000_000_000_000n,
  shares: 1_000n,
  min0: 0n,
  min1: 0n,
  tipBps: 10,
  epoch: 0n,
  deadline: 2_000_000_000n,
};
const sign = async (o = unsigned, who = holder): Promise<SignedOrder> => ({
  ...o,
  signature: await who.signTypedData(orderTypedData(CHAIN, o)),
});

const SETTINGS = { curator: '0x00000000000000000000000000000000000000c0', standing: 1, maxAge: 172_800n, source: '0x00000000000000000000000000000000000000aa' } as const;
const NOW = 1_800_000_000n;
const view = (over: Partial<Parameters<typeof decide>[1]> = {}): Parameters<typeof decide>[1] => ({
  now: NOW,
  settings: SETTINGS,
  epochOnChain: 0n,
  signerOk: true,
  price: { ok: true, size: 64, sqrtPriceX96: 2_000_000_000_000_000_000_000_000n, updatedAt: NOW - 60n },
  ...over,
});

describe('the EIP-712 digest is the contract\'s', () => {
  test('poolId is keccak256(abi.encode(PoolKey)) and matches the live Unichain Sepolia pool', () => {
    expect(poolIdOf(KEY)).toBe('0xc86f6ee15e0f6a9e9d47e42ac09c2059113cb4e31040ae80a2360a67d01596ae');
  });
  test('the digest equals the hand-built Standing.digest', () => {
    const DOMAIN_TYPEHASH = keccak256(new TextEncoder().encode('EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)'));
    const ORDER_TYPEHASH = keccak256(new TextEncoder().encode('StandingOrder(bytes32 pool,address owner,uint8 kind,uint160 trigger,uint256 shares,uint256 min0,uint256 min1,uint16 tipBps,uint64 epoch,uint256 deadline)'));
    const domain = keccak256(encodeAbiParameters(
      [{ type: 'bytes32' }, { type: 'bytes32' }, { type: 'bytes32' }, { type: 'uint256' }, { type: 'address' }],
      [DOMAIN_TYPEHASH, keccak256(new TextEncoder().encode('Mandate')), keccak256(new TextEncoder().encode('1')), 1301n, HOOK],
    ));
    const o = unsigned;
    const body = keccak256(encodeAbiParameters(
      ['bytes32', 'bytes32', 'address', 'uint8', 'uint160', 'uint256', 'uint256', 'uint256', 'uint16', 'uint64', 'uint256'].map((type) => ({ type })),
      [ORDER_TYPEHASH, poolIdOf(KEY), o.owner, o.kind, o.trigger, o.shares, o.min0, o.min1, o.tipBps, o.epoch, o.deadline],
    ));
    const want = keccak256(`0x1901${domain.slice(2)}${body.slice(2)}` as Hex);
    expect(orderDigest(CHAIN, o)).toBe(want);
  });
});

describe('decide (due / not due / expired / wrong signer, and the rest of Standing.check)', () => {
  test('due: EXIT_BELOW with Chainlink at or below the trigger', async () => {
    const o = await sign();
    expect(decide(o, view())).toEqual({ status: 'due' });
    expect(decide(o, view({ price: { ...view().price, sqrtPriceX96: o.trigger } })).status).toBe('due');
  });
  test('not due: EXIT_BELOW with Chainlink above the trigger', async () => {
    const o = await sign();
    expect(decide(o, view({ price: { ...view().price, sqrtPriceX96: o.trigger + 1n } })).status).toBe('not-due');
  });
  test('EXIT_ABOVE fires at or above, not below', async () => {
    const o = await sign({ ...unsigned, kind: EXIT_ABOVE, trigger: 1_000_000n });
    expect(decide(o, view()).status).toBe('due');
    const hi = await sign({ ...unsigned, kind: EXIT_ABOVE, trigger: 3_000_000_000_000_000_000_000_000_000n });
    expect(decide(hi, view()).status).toBe('not-due');
  });
  test('expired: one second past the deadline', async () => {
    const o = await sign();
    const atDeadline = { ...view().price, updatedAt: o.deadline - 60n };
    expect(decide(o, view({ now: o.deadline, price: atDeadline })).status).toBe('due');
    expect(decide(o, view({ now: o.deadline + 1n, price: atDeadline })).status).toBe('expired');
  });
  test('wrong signer: an order signed by someone else, checked offline', async () => {
    const forged = await sign(unsigned, stranger);
    expect(await verifySigner(CHAIN, forged, false)).toBe(false);
    expect(await verifySigner(CHAIN, await sign(), false)).toBe(true);
    expect(decide(forged, view({ signerOk: false })).status).toBe('wrong-signer');
  });
  test('a changed field after signing is a wrong signer too', async () => {
    const o = await sign();
    expect(await verifySigner(CHAIN, { ...o, shares: o.shares + 1n }, false)).toBe(false);
  });
  test('a contract owner is left to eth_call (ERC-1271)', async () => {
    expect(await verifySigner(CHAIN, await sign(unsigned, stranger), true)).toBe('left-to-eth-call');
  });
  test('stale epoch: the holder cancelled (epoch raised)', async () => {
    expect(decide(await sign(), view({ epochOnChain: 1n })).status).toBe('stale-epoch');
  });
  test('unknown pool and standing off', async () => {
    const o = await sign();
    expect(decide(o, view({ settings: { ...SETTINGS, curator: '0x0000000000000000000000000000000000000000' } })).status).toBe('unknown-pool');
    expect(decide(o, view({ settings: { ...SETTINGS, standing: 0 } })).status).toBe('standing-off');
  });
  test('tip above 20 bps', async () => {
    expect(decide(await sign({ ...unsigned, tipBps: 21 }), view()).status).toBe('tip-too-high');
  });
  test('no price: stale, from the future, wrong size, out of range, failed call', async () => {
    const o = await sign();
    const p = view().price;
    expect(decide(o, view({ price: { ...p, updatedAt: NOW - 172_801n } })).status).toBe('no-price');
    expect(decide(o, view({ price: { ...p, updatedAt: NOW - 172_800n } })).status).toBe('due');
    expect(decide(o, view({ price: { ...p, updatedAt: NOW + 1n } })).status).toBe('no-price');
    expect(decide(o, view({ price: { ...p, size: 96 } })).status).toBe('no-price');
    expect(decide(o, view({ price: { ...p, sqrtPriceX96: MAX_SQRT_PRICE } })).status).toBe('no-price');
    expect(decide(o, view({ price: { ...p, ok: false } })).status).toBe('no-price');
  });
  test('the contract\'s order of checks: an expired order with a bad signature reads expired', async () => {
    const forged = await sign(unsigned, stranger);
    expect(decide(forged, view({ now: forged.deadline + 1n, signerOk: false })).status).toBe('expired');
  });
  test('wrong hook: an order for another hook is not this runner\'s', async () => {
    const o = await sign({ ...unsigned, key: { ...KEY, hooks: '0x0000000000000000000000000000000000000001' } });
    expect(decide(o, view(), HOOK).status).toBe('wrong-hook');
  });
});

describe('the call', () => {
  test('runOrder calldata starts with the selector and round-trips', async () => {
    const o = await sign();
    const c = runOrderCall(CHAIN, o);
    expect(c.to).toBe(HOOK);
    expect(c.selector).toBe('0x6676e575'); // cast sig of runOrder's full signature
    expect(c.data.slice(0, 10)).toBe(c.selector);
    const back = decodeFunctionData({ abi: mandateAbi, data: c.data });
    expect(back.functionName).toBe('runOrder');
    expect((back.args?.[0] as { shares: bigint }).shares).toBe(o.shares);
    expect(back.args?.[1]).toBe(o.signature);
  });
  test('reverts decode to IMandate names', () => {
    expect(decodeRevert('0xcbc95a6c')).toBe('NotTriggered()'); // cast sig "NotTriggered()"
    expect(decodeRevert('0x12345678')).toBe('unknown revert 0x12345678');
  });
});
