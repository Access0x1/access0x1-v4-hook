// The review status of this release, for the pages. The logic is in review-core.mjs (shared with `npm run verify`);
// this file adds the signature check, which is viem's: it checks a plain wallet's signature without the network, and
// a smart-contract wallet's (a Safe's) through the chain, ERC-1271.

import { createPublicClient, http, type Address, type Hex } from "viem";
import reviewConfigJson from "../review.config.json";
import { loadReviewStatus, type ReviewConfig, type ReviewState, type VerifyInput } from "./review-core.mjs";

export const reviewConfig = reviewConfigJson as unknown as ReviewConfig;

export async function verifyWithViem(i: VerifyInput): Promise<boolean> {
  const client = createPublicClient({ transport: http(i.rpc ?? undefined) });
  return client.verifyMessage({ address: i.signer as Address, message: i.message, signature: i.signature as Hex });
}

export function reviewStatus(treeHash: string, fetchImpl?: typeof fetch): Promise<ReviewState> {
  return loadReviewStatus({ treeHash, config: reviewConfig, fetchImpl, verify: verifyWithViem });
}
