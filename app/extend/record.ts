// OUR RECORD CHECK FOR THE HOOK: a v4 hook's callbacks are named by the low 14 bits of its address. If the bits and the hook's own
// getHookPermissions() differ, the PoolManager calls the wrong callbacks and NOTHING reverts: the failure is silent. So the page shows
// the check, bit by bit: the address's bits, the permissions the hook declares, and the mask the design fixed (0x28C8).

import type { Address } from "viem";

export const HOOK_MASK = 0x28c8;
export const ALL_HOOK_BITS = 0x3fff;

/** v4-core Hooks.sol flag order, highest bit first. */
export const FLAGS = [
  ["beforeInitialize", 1 << 13],
  ["afterInitialize", 1 << 12],
  ["beforeAddLiquidity", 1 << 11],
  ["afterAddLiquidity", 1 << 10],
  ["beforeRemoveLiquidity", 1 << 9],
  ["afterRemoveLiquidity", 1 << 8],
  ["beforeSwap", 1 << 7],
  ["afterSwap", 1 << 6],
  ["beforeDonate", 1 << 5],
  ["afterDonate", 1 << 4],
  ["beforeSwapReturnDelta", 1 << 3],
  ["afterSwapReturnDelta", 1 << 2],
  ["afterAddLiquidityReturnDelta", 1 << 1],
  ["afterRemoveLiquidityReturnDelta", 1 << 0],
] as const;

export type FlagName = (typeof FLAGS)[number][0];
export type Permissions = Record<FlagName, boolean>;

export const bitsOf = (p: Permissions): number => FLAGS.reduce((acc, [name, bit]) => (p[name] ? acc | bit : acc), 0);
export const addressBits = (address: Address): number => Number(BigInt(address) & BigInt(ALL_HOOK_BITS));
export const hex4 = (bits: number): string => "0x" + bits.toString(16).toUpperCase().padStart(4, "0");

export type BitRow = { name: FlagName; bit: string; inMask: boolean; inAddress: boolean | null; declared: boolean | null; agrees: boolean };
export type HookCheck = { ok: boolean; mask: string; address: string | null; declared: string | null; rows: BitRow[]; says: string };

/**
 * The check. `address` is the hook's address (null before deployment), `declared` what getHookPermissions() returned at a read (null when
 * no read ran). It is OK only when all three agree on all 14 bits; with nothing read it is never OK, it says what is missing.
 */
export function checkHook(address: Address | null, declared: Permissions | null): HookCheck {
  const a = address ? addressBits(address) : null;
  const d = declared ? bitsOf(declared) : null;
  const rows: BitRow[] = FLAGS.map(([name, bit]) => {
    const inMask = (HOOK_MASK & bit) !== 0;
    const inAddress = a === null ? null : (a & bit) !== 0;
    const isDeclared = d === null ? null : (d & bit) !== 0;
    return { name, bit: hex4(bit), inMask, inAddress, declared: isDeclared, agrees: inAddress === inMask && isDeclared === inMask };
  });
  const ok = a === HOOK_MASK && d === HOOK_MASK;
  const says =
    a === null
      ? "No hook address in the record yet: nothing to check."
      : d === null
        ? `The address carries ${hex4(a)}; the hook's own permissions were not read, so the check is not done.`
        : ok
          ? `The address, the hook's own permissions and the design all say ${hex4(HOOK_MASK)}.`
          : `MISMATCH: the address says ${hex4(a)}, the hook declares ${hex4(d)}, the design says ${hex4(HOOK_MASK)}. Do not use this hook.`;
  return { ok, mask: hex4(HOOK_MASK), address: a === null ? null : hex4(a), declared: d === null ? null : hex4(d), rows, says };
}
