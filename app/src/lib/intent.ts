import { hashTypedData, type Address, type Hex } from "viem";

// The curator's signed range, exactly as ../src/Access0x1Intents.sol defines it:
//   EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)
//     name "Access0x1V4Hook", version "1", the chain, the hook's own address (the library runs by DELEGATECALL)
//   RangeIntent(bytes32 poolId,int24 tickLower,int24 tickUpper,uint256 nonce,uint256 deadline)
// The page checks this digest against lens.digest(hook, id, lower, upper, nonce, deadline) before it asks the
// wallet to sign, and refuses to sign when they differ.

export const intentTypes = {
  RangeIntent: [
    { name: "poolId", type: "bytes32" },
    { name: "tickLower", type: "int24" },
    { name: "tickUpper", type: "int24" },
    { name: "nonce", type: "uint256" },
    { name: "deadline", type: "uint256" },
  ],
} as const;

export type Intent = { poolId: Hex; tickLower: number; tickUpper: number; nonce: bigint; deadline: bigint };

export const intentDomain = (chainId: number, hook: Address) =>
  ({ name: "Access0x1V4Hook", version: "1", chainId, verifyingContract: hook }) as const;

export function intentTypedData(chainId: number, hook: Address, intent: Intent) {
  return {
    domain: intentDomain(chainId, hook),
    types: intentTypes,
    primaryType: "RangeIntent" as const,
    message: intent,
  };
}

export const intentDigest = (chainId: number, hook: Address, intent: Intent) =>
  hashTypedData(intentTypedData(chainId, hook, intent));
