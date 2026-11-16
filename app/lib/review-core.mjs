// The review list: the one signed file that says which releases of this template were reviewed, and which were taken down.
//
// Immutable is about the CODE of a release (a tree hash, see tree-hash.mjs). Revocable is about OUR LISTING of it: the
// list can say "revoked" the moment a release is found to be abused, and every copy that checks the list then says
// REVOKED. The list is append-only (every earlier entry stays) and signed by the Safe that holds it (an ERC-1271
// message signature, checked on chain). It cannot touch the contracts, and it cannot stop anyone running the same
// files from their own disk: it is a statement, nothing more.
//
// Plain JavaScript with no dependency; the signature check is passed in by the caller (viem), so this file is
// testable and runs unchanged in `node scripts/verify.mjs`, in the pages and in the tests.

export const REVIEW_PREFIX = "GitHat review list v1\n";
const HEX64 = /^[0-9a-f]{64}$/;
const KINDS = new Set(["template", "app"]);
const STATUSES = new Set(["reviewed", "revoked"]);

/**
 * JSON with sorted keys and no whitespace: the same value always gives the same text.
 * @param {unknown} value
 * @returns {string}
 */
export function canonicalJson(value) {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
  if (value && typeof value === "object") {
    const o = /** @type {Record<string, unknown>} */ (value);
    return `{${Object.keys(o)
      .sort()
      .map((k) => `${JSON.stringify(k)}:${canonicalJson(o[k])}`)
      .join(",")}}`;
  }
  return JSON.stringify(value);
}

/** The message the signer signs: a fixed prefix and the canonical entries. */
export function reviewMessage(entries) {
  return REVIEW_PREFIX + canonicalJson(entries);
}

/** Checks the shape of a list read from the network. Returns the list or the reason it was refused. */
export function parseReviewList(value) {
  if (!value || typeof value !== "object") return { ok: false, reason: "the review list is not an object" };
  const v = /** @type {Record<string, unknown>} */ (value);
  if (v.version !== 1) return { ok: false, reason: "the review list has an unknown version" };
  if (typeof v.signature !== "string" || !/^0x[0-9a-fA-F]+$/.test(v.signature)) return { ok: false, reason: "the review list has no signature" };
  if (!Array.isArray(v.entries)) return { ok: false, reason: "the review list has no entries" };
  for (const [i, e] of v.entries.entries()) {
    if (!e || typeof e !== "object") return { ok: false, reason: `entry ${i} is not an object` };
    const x = /** @type {Record<string, unknown>} */ (e);
    if (typeof x.treeHash !== "string" || !HEX64.test(x.treeHash)) return { ok: false, reason: `entry ${i} has a bad tree hash` };
    if (!KINDS.has(/** @type {string} */ (x.kind))) return { ok: false, reason: `entry ${i} has a bad kind` };
    if (!STATUSES.has(/** @type {string} */ (x.status))) return { ok: false, reason: `entry ${i} has a bad status` };
    if (typeof x.version !== "string" || typeof x.date !== "string") return { ok: false, reason: `entry ${i} has no version or date` };
  }
  return { ok: true, list: /** @type {any} */ (v) };
}

/**
 * The status of one tree hash. The LAST entry for it decides, so a later revocation always wins over an earlier review.
 * @param {{ treeHash: string, status: string, reason?: string, date?: string, version?: string, noteHash?: string }[]} entries
 * @param {string} treeHash
 */
export function statusFor(entries, treeHash) {
  const mine = entries.filter((e) => e.treeHash === treeHash);
  const last = mine[mine.length - 1];
  if (!last) return { status: "unreviewed", detail: "This release is not on the review list." };
  if (last.status === "revoked") return { status: "revoked", detail: `Revoked${last.date ? ` on ${last.date}` : ""}${last.reason ? `: ${last.reason}` : "."}` };
  return { status: "reviewed", detail: `Reviewed${last.version ? `, version ${last.version}` : ""}${last.date ? `, ${last.date}` : ""}.` };
}

/**
 * Reads the review list and says what it says about `treeHash`. If the list cannot be reached, or its signature does not
 * check out, the answer is "unknown": it is never "reviewed".
 * @param {{
 *   treeHash: string,
 *   config: { listUrl: string | null, signer: string | null, signerChainId: number | null, signerRpc: string | null },
 *   fetchImpl?: typeof fetch,
 *   verify: (input: { signer: string, message: string, signature: string, chainId: number | null, rpc: string | null }) => Promise<boolean>,
 *   timeoutMs?: number,
 * }} input
 * @returns {Promise<{ status: "reviewed" | "unreviewed" | "revoked" | "unknown", detail: string }>}
 */
export async function loadReviewStatus({ treeHash, config, fetchImpl = fetch, verify, timeoutMs = 5000 }) {
  if (!config.listUrl || !config.signer) return { status: "unknown", detail: "No review list is set in this copy (a draft). Review status unknown." };
  let body;
  try {
    const res = await fetchImpl(config.listUrl, { signal: AbortSignal.timeout(timeoutMs), cache: "no-store" });
    if (!res.ok) return { status: "unknown", detail: `The review list could not be read (HTTP ${res.status}). Review status unknown.` };
    body = await res.json();
  } catch {
    return { status: "unknown", detail: "The review list could not be reached. Review status unknown." };
  }
  const parsed = parseReviewList(body);
  if (!parsed.ok) return { status: "unknown", detail: `${parsed.reason}. Review status unknown.` };
  let signed = false;
  try {
    signed = await verify({ signer: config.signer, message: reviewMessage(parsed.list.entries), signature: parsed.list.signature, chainId: config.signerChainId, rpc: config.signerRpc });
  } catch {
    signed = false;
  }
  if (!signed) return { status: "unknown", detail: "The review list's signature did not check out. Review status unknown." };
  return statusFor(parsed.list.entries, treeHash);
}
