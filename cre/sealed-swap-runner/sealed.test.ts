// The leak boundary of the sealed swap runner, written and run red before sealed.ts existed.
//
// It runs the real handler (makeOnCron) with a fake TeeRuntime: the sealed order and its salt as fake vault
// values, and a fake JSON-RPC node that records every request leaving the enclave. Until the seal can run,
// no field of the order, no salt and no wallet may appear in a log line, the returned result or any RPC
// request. When it can run, the result IS the run call, which reveals all of it by design (PrivateSwap's
// own words: "Once it runs ALL of it is public"); a positive control checks that.
import { describe, expect, test } from 'bun:test';
import type { TeeRuntime } from '@chainlink/cre-sdk';
import { decodeFunctionData, encodeAbiParameters, getAddress, keccak256, numberToHex, toHex, type Address, type Hex } from 'viem';
import { type SealedConfig, type Status, commitmentOf, makeOnCron, privateSwapAbi, sealIdOf } from './sealed';

const PRIVATE_SWAP = getAddress('0x00000000000000000000000000000000005ea1ed'); // a fixture address: PrivateSwap is deployed nowhere
const WALLET = getAddress('0x1234567890abcdef1234567890abcdef12345678');
const ORDER = {
  key: {
    currency0: '0x0000000000000000000000000000000000000000' as `0x${string}`,
    currency1: getAddress('0xc0ffee254729296a45a3885639ac7e10f9d54979'),
    fee: 8388608,
    tickSpacing: 20,
    hooks: getAddress('0x93cf29d3b67b89382a2e92585e3b1d10b543a8c8'),
  },
  zeroForOne: false,
  amountIn: 123456789012345n,
  minOut: 987654321098n,
  to: getAddress('0x7777777777777777777777777777777777777a11'),
  deadline: 1999999937n,
} as const;
const SALT = '0x5a175a175a175a175a175a175a175a175a175a175a175a175a175a175a17ab01' as Hex;

const config: SealedConfig = {
  schedule: '*/30 * * * * *',
  rpcUrl: 'https://rpc.fixture.invalid',
  chainId: 1301,
  privateSwap: PRIVATE_SWAP,
  orderSecretId: 'SEALED_ORDER',
  saltSecretId: 'SEALED_SALT',
};

const vaultOrder = JSON.stringify({
  wallet: WALLET,
  key: ORDER.key,
  zeroForOne: ORDER.zeroForOne,
  amountIn: ORDER.amountIn.toString(),
  minOut: ORDER.minOut.toString(),
  to: ORDER.to,
  deadline: ORDER.deadline.toString(),
});

type Chain = { head: bigint; headTime: bigint; seal: { block: bigint; time: bigint } | null };

const run = (chain: Chain, cfg: SealedConfig = config, orderJson: string = vaultOrder) => {
  const logs: string[] = [];
  const requests: string[] = [];
  const vault: Record<string, string> = { SEALED_ORDER: orderJson, SEALED_SALT: SALT };
  const secret = (id: string) => {
    if (!(id in vault)) throw new Error(`secret not found: ${id}`);
    return { id, value: vault[id], namespace: 'main', owner: '' };
  };
  const runtime = {
    config: cfg,
    now: () => new Date(Number(chain.headTime) * 1000),
    log: (m: string) => logs.push(m),
    getSecret: (r: { id: string }) => ({ result: () => secret(r.id) }),
    getSecrets: (rs: Array<{ id: string }>) => ({ result: () => Object.fromEntries(rs.map((r) => [r.id, secret(r.id)])) }),
  } as unknown as TeeRuntime<SealedConfig>;
  const rpc = (_rt: unknown, body: string): string => {
    requests.push(body);
    const calls = JSON.parse(body) as Array<{ id: number; method: string; params: unknown[] }>;
    return JSON.stringify(
      calls.map((c) => {
        if (c.method === 'eth_chainId') return { jsonrpc: '2.0', id: c.id, result: numberToHex(cfg.chainId) };
        if (c.method === 'eth_getBlockByNumber')
          return { jsonrpc: '2.0', id: c.id, result: { number: numberToHex(chain.head), timestamp: numberToHex(chain.headTime) } };
        const s = chain.seal ?? { block: 0n, time: 0n };
        return {
          jsonrpc: '2.0',
          id: c.id,
          result: encodeAbiParameters([{ type: 'uint64' }, { type: 'uint64' }], [s.block, s.time]),
        };
      }),
    );
  };
  const result = makeOnCron({ rpc })(runtime, {} as never);
  return { logs, requests, result: JSON.stringify(result), parsed: result };
};

// Every form an order field or the salt could take in text: decimal, 0x-hex, 32-byte padded hex, address.
const pad = (n: bigint) => n.toString(16).padStart(64, '0');
const secretForms = [
  ORDER.amountIn.toString(), pad(ORDER.amountIn), ORDER.amountIn.toString(16),
  ORDER.minOut.toString(), pad(ORDER.minOut), ORDER.minOut.toString(16),
  ORDER.deadline.toString(), pad(ORDER.deadline),
  ORDER.to.slice(2).toLowerCase(), ORDER.key.currency1.slice(2).toLowerCase(),
  SALT.slice(2).toLowerCase(), WALLET.slice(2).toLowerCase(),
];
const leaks = (text: string) => secretForms.filter((f) => text.toLowerCase().includes(f));

const HEAD = 5_000_000n;
const T = 1_795_000_000n;
const states: Array<[string, Chain, Status]> = [
  ['no seal on chain', { head: HEAD, headTime: T, seal: null }, 'no-seal'],
  ['sealed in the head block: too soon', { head: HEAD, headTime: T, seal: { block: HEAD + 1n, time: T } }, 'too-soon'],
  ['seal older than one day', { head: HEAD, headTime: T, seal: { block: HEAD - 10n, time: T - 86_401n } }, 'seal-expired'],
  ['past the order deadline', { head: HEAD, headTime: ORDER.deadline + 1n, seal: { block: HEAD - 1n, time: ORDER.deadline - 100n } }, 'past-deadline'],
];

describe('leak boundary before the run call', () => {
  for (const [name, chain, status] of states) {
    test(`${name}: status ${status}, nothing of the order, salt or wallet in logs, result or RPC requests`, () => {
      const r = run(chain);
      expect(r.parsed.status).toBe(status);
      expect(r.parsed.call).toBeUndefined();
      expect(r.logs.length).toBeGreaterThan(0);
      for (const text of [...r.logs, r.result, ...r.requests]) expect(leaks(text)).toEqual([]);
    });
  }
  test('the RPC request carries only the seal id, which is public once sealed (wallet and commitment are in the Sealed event)', () => {
    const r = run(states[1][1]);
    const id = sealIdOf(WALLET, commitmentOf(config.chainId, PRIVATE_SWAP, ORDER, SALT));
    expect(r.requests.join('').toLowerCase()).toContain(id.slice(2).toLowerCase());
  });
});

describe('the run call (reveals the order by design)', () => {
  const ready = run({ head: HEAD, headTime: T, seal: { block: HEAD, time: T - 12n } });
  test('from the block after the seal: status ready and the run call', () => {
    expect(ready.parsed.status).toBe('ready');
    expect(ready.parsed.call?.to).toBe(PRIVATE_SWAP);
    expect(ready.parsed.call?.data.slice(0, 10)).toBe('0xe4a30f3a'); // cast sig run(address,(...),bytes32)
  });
  test('the call decodes to exactly the vault order, wallet and salt (positive control: the fields are there)', () => {
    const d = decodeFunctionData({ abi: privateSwapAbi, data: ready.parsed.call!.data as Hex });
    expect(d.functionName).toBe('run');
    expect(d.args?.[0]).toBe(WALLET);
    expect(d.args?.[1]).toEqual(ORDER);
    expect(d.args?.[2]).toBe(SALT);
    expect(leaks(ready.result).length).toBeGreaterThan(0);
  });
  test('ERC-20 in: anyone may send, no value', () => {
    expect(ready.parsed.call?.value).toBe('0'); // tokenIn is currency1, an ERC-20
    expect(ready.parsed.call?.from).toBeUndefined();
  });
  test('native in: the wallet itself must send, with value = amountIn (PrivateSwap.WrongValue otherwise)', () => {
    const nativeOrder = JSON.stringify({ ...JSON.parse(vaultOrder), zeroForOne: true });
    const native = run({ head: HEAD, headTime: T, seal: { block: HEAD, time: T } }, config, nativeOrder);
    // the seal id the fixture answers for does not depend on the order here, so the state is ready
    expect(native.parsed.call?.from).toBe(WALLET);
    expect(native.parsed.call?.value).toBe(ORDER.amountIn.toString());
  });
  test('even when ready, no log line carries the order', () => {
    for (const line of ready.logs) expect(leaks(line)).toEqual([]);
  });
});

describe('commitment', () => {
  test('commitmentOf is keccak256(abi.encode(chainid, privateSwap, order, salt)), the contract\'s', () => {
    const want = keccak256(
      encodeAbiParameters(
        [
          { type: 'uint256' },
          { type: 'address' },
          {
            type: 'tuple',
            components: [
              { type: 'tuple', components: [{ type: 'address' }, { type: 'address' }, { type: 'uint24' }, { type: 'int24' }, { type: 'address' }] },
              { type: 'bool' }, { type: 'uint128' }, { type: 'uint128' }, { type: 'address' }, { type: 'uint64' },
            ],
          },
          { type: 'bytes32' },
        ],
        [1301n, PRIVATE_SWAP, [[ORDER.key.currency0, ORDER.key.currency1, ORDER.key.fee, ORDER.key.tickSpacing, ORDER.key.hooks], ORDER.zeroForOne, ORDER.amountIn, ORDER.minOut, ORDER.to, ORDER.deadline], SALT],
      ),
    );
    expect(commitmentOf(1301, PRIVATE_SWAP, ORDER, SALT)).toBe(want);
    expect(sealIdOf(WALLET, want)).toBe(keccak256(encodeAbiParameters([{ type: 'address' }, { type: 'bytes32' }], [WALLET, want])));
  });
  test('a missing vault secret fails closed', () => {
    expect(() => run(states[0][1], { ...config, saltSecretId: 'NOT_THERE' })).toThrow('secret not found');
  });
  test('control: a planted leak would be caught', () => {
    expect(leaks(`amount ${ORDER.amountIn}`).length).toBeGreaterThan(0);
    expect(leaks(toHex(ORDER.minOut, { size: 32 })).length).toBeGreaterThan(0);
  });
});

// Ethereum first (owner, 2026-11-30): the production config is Ethereum's. Until PrivateSwap is deployed there its address in the
// config is a REPLACE note; a run with such a config must fail closed before it reads the vault or asks any node.
describe('config guard (Ethereum production)', () => {
  test('a PrivateSwap that is not an address fails closed, before the vault and before the node', () => {
    const cfg = { ...config, chainId: 1, privateSwap: 'REPLACE: the PrivateSwap on Ethereum' as Address };
    expect(() => run(states[0][1], cfg)).toThrow('privateSwap is not an address');
  });
  test('the production config targets Ethereum (chain 1) and names the vault ids, never a value', async () => {
    const prod = (await import('./config.production.json')).default as Record<string, unknown>;
    expect(prod.chainId).toBe(1);
    expect(prod.orderSecretId).toBe('SEALED_ORDER');
    expect(prod.saltSecretId).toBe('SEALED_SALT');
    expect(String(prod.rpcUrl).startsWith('https://')).toBe(true);
  });
});
