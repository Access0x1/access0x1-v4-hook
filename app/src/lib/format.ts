import { formatUnits } from "viem";

export const short = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`;

/** A token amount in full decimals (never rounded), with its unit. */
export const amount = (raw: bigint, decimals: number, unit: string) => `${formatUnits(raw, decimals)} ${unit}`;

/** value/hold, where 1e18 is exactly holding: shown as a ratio with all 18 decimals. */
export const ratioText = (r: bigint) => formatUnits(r, 18);

export const blockNo = (b: bigint) => b.toLocaleString("en-US");

export function age(updatedAt: bigint, now = BigInt(Math.floor(Date.now() / 1000))): string {
  const s = Number(now - updatedAt);
  if (s < 0) return "in the future";
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  return h > 0 ? `${h} h ${m} min ago` : `${m} min ${s % 60} s ago`;
}

export const utc = (unix: bigint) => new Date(Number(unix) * 1000).toISOString().replace("T", " ").replace(".000Z", " UTC");
