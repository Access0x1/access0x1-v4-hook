// THE ONE PLACE A SIGNATURE IS MADE: the curator's signed range (STEER), as EIP-712 typed data that mirrors src/libraries/Intents.sol:
//
//   domain   EIP712Domain(string name,string version,uint256 chainId,address verifyingContract) = ("Mandate", "1", chainId, hook)
//   message  Range(bytes32 pool,int24 lower,int24 upper,address sender,uint256 nonce,uint256 deadline)
//   digest   keccak256("\x19\x01" || domainSeparator || hashStruct(message))
//
// The nonce is the pool's book.nonce at the time of signing; a signed range is used once. `sender` is who may send it: the zero address
// lets anyone send it, any other address only that one (plan 02 F2 A6: nobody can lift a signed range out of the mempool and send it first). extend/tests/sign.test.ts reads both type strings
// from Intents.sol and checks that these types give the same type hashes and the same digest.

import { hashTypedData, type Address, type Hex } from "viem";
import type { Eip1193 } from "../lib/kit/wallet";

export const RANGE_TYPES = {
  Range: [
    { name: "pool", type: "bytes32" },
    { name: "lower", type: "int24" },
    { name: "upper", type: "int24" },
    { name: "sender", type: "address" },
    { name: "nonce", type: "uint256" },
    { name: "deadline", type: "uint256" },
  ],
} as const;

export type RangeMessage = { pool: Hex; lower: number; upper: number; sender: Address; nonce: bigint; deadline: bigint };

export function rangeTypedData(chainId: number, hook: Address, message: RangeMessage) {
  return {
    domain: { name: "Mandate", version: "1", chainId, verifyingContract: hook },
    types: RANGE_TYPES,
    primaryType: "Range" as const,
    message,
  };
}

export const rangeDigest = (chainId: number, hook: Address, message: RangeMessage): Hex => hashTypedData(rangeTypedData(chainId, hook, message));

/** The exact JSON the wallet is asked to sign (eth_signTypedData_v4 wants numbers as decimal strings). */
export function typedDataJson(chainId: number, hook: Address, message: RangeMessage): string {
  const t = rangeTypedData(chainId, hook, message);
  return JSON.stringify(
    {
      types: {
        EIP712Domain: [
          { name: "name", type: "string" },
          { name: "version", type: "string" },
          { name: "chainId", type: "uint256" },
          { name: "verifyingContract", type: "address" },
        ],
        ...t.types,
      },
      domain: t.domain,
      primaryType: t.primaryType,
      message: { pool: message.pool, lower: message.lower, upper: message.upper, sender: message.sender, nonce: message.nonce.toString(), deadline: message.deadline.toString() },
    },
    null,
    2,
  );
}

/** Asks the wallet to sign exactly the JSON above. Nothing is sent to the chain here: a signature is only a message until someone sends steer. */
export async function signRange(provider: Eip1193, signer: Address, chainId: number, hook: Address, message: RangeMessage): Promise<Hex> {
  return (await provider.request({ method: "eth_signTypedData_v4", params: [signer, typedDataJson(chainId, hook, message)] })) as Hex;
}
