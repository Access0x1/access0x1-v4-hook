export type ReviewEntry = {
  treeHash: string;
  kind: "template" | "app";
  version: string;
  status: "reviewed" | "revoked";
  date: string;
  noteHash?: string;
  reason?: string;
};
export type ReviewList = { version: 1; entries: ReviewEntry[]; signature: string };
export type ReviewConfig = { listUrl: string | null; signer: string | null; signerChainId: number | null; signerRpc: string | null };
export type ReviewState = { status: "reviewed" | "unreviewed" | "revoked" | "unknown"; detail: string };
export type VerifyInput = { signer: string; message: string; signature: string; chainId: number | null; rpc: string | null };

export const REVIEW_PREFIX: string;
export function canonicalJson(value: unknown): string;
export function reviewMessage(entries: unknown): string;
export function parseReviewList(value: unknown): { ok: true; list: ReviewList } | { ok: false; reason: string };
export function statusFor(entries: ReviewEntry[], treeHash: string): ReviewState;
export function loadReviewStatus(input: {
  treeHash: string;
  config: ReviewConfig;
  fetchImpl?: typeof fetch;
  verify: (input: VerifyInput) => Promise<boolean>;
  timeoutMs?: number;
}): Promise<ReviewState>;
