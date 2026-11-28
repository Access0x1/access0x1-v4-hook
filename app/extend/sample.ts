// SAMPLE NUMBERS, shown only while nothing is deployed, and always under the Sample tag. They are made up: two made-up tokens, a made-up
// curator, a pool that does not exist. They obey the hook's rules (2 x offsetMax < widthMin, base <= cap <= 1%) so the pictures are the
// shape a real pool would have. The real reads replace them the moment the record names a deployed hook and a read returns.

import type { Book, RefPrice, Settings, Slot0 } from "./lens";
import { sqrtAtTick } from "./math";

export const SAMPLE_BLOCK = 100n; // the block after the sample book last looked (99), so its move is still owed
export const SAMPLE_NOW = 1_763_300_000n;
export const SAMPLE_TOKENS = { token0: { symbol: "SAMPLE-A", decimals: 18 }, token1: { symbol: "SAMPLE-B", decimals: 18 } } as const;
export const SAMPLE_KEY = {
  currency0: "0x000000000000000000000000000000000000000A",
  currency1: "0x000000000000000000000000000000000000000B",
  fee: 0x800000,
  tickSpacing: 60,
} as const;
export const SAMPLE_POOL_ID = "0x0000000000000000000000000000000000000000000000000000000000005a01" as const;

export const SAMPLE_SETTINGS: Settings = {
  curator: "0x00000000000000000000000000000000000000C1",
  feeCapBps: 1000,
  vestPeriod: 2_592_000,
  maxAge: 3600,
  source: "0x00000000000000000000000000000000000000D1",
  widthMin: 600,
  widthMax: 6000,
  offsetMax: 120,
  capacity: 10n ** 30n,
  feeBase: 500,
  feeCap: 10_000,
  gapSlope: 2,
  moveSlope: 5,
  flow: 0,
  receipts: 0,
  payeeRegistry: "0x0000000000000000000000000000000000000000",
  windowStart: 0,
  windowEnd: 0,
  router: "0x0000000000000000000000000000000000000000",
  standing: 0,
  shareBps: 0,
  registry: "0x0000000000000000000000000000000000000000",
  plugin: "0x0000000000000000000000000000000000000000",
  gate: 0,
  gateRoot: "0x0000000000000000000000000000000000000000000000000000000000000000",
  gateVerifier: "0x0000000000000000000000000000000000000000",
};

export const SAMPLE_BOOK: Book = {
  lower: -480,
  upper: 720,
  lookedBlock: 99n,
  movedBlock: 80n,
  nonce: 3n,
  lastRefTick: 100,
  moveTicks: 0,
  moveBlock: 0n,
  idle0: 1_250_000_000_000_000_000n,
  idle1: 980_000_000_000_000_000n,
  hold0: 40_000_000_000_000_000_000n,
  hold1: 41_000_000_000_000_000_000n,
  marks: { hwm: 10n ** 18n, clawBase: 10n ** 18n, clawTop: 10n ** 18n, unvested: 0n, vestLast: 0n, vestEnd: 0n },
};

export const SAMPLE_SLOT0: Slot0 = { sqrtPriceX96: sqrtAtTick(160), tick: 160, protocolFee: 0, lpFee: 0 };
export const SAMPLE_REF: RefPrice = { sqrtPriceX96: sqrtAtTick(120), updatedAt: SAMPLE_NOW - 840n };
export const SAMPLE_REF_TICK = 120;
export const SAMPLE_SHARES = 25_000_000_000_000_000_000n;
export const SAMPLE_SUPPLY = 1_000_000_000_000_000_000_000n;
export const SAMPLE_LIQUIDITY = 900_000_000_000_000_000_000n;
export const SAMPLE_EXIT = { out0: 1_031_250_000_000_000_000n, out1: 1_049_500_000_000_000_000n };
