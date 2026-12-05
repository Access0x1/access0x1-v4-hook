// THE ONE PLACE A SIGNATURE IS MADE: the curator's signed width (STEER), as EIP-712 typed data that mirrors src/libraries/Intents.sol:
//
//   domain   EIP712Domain(string name,string version,uint256 chainId,address verifyingContract) = ("Mandate", "1", chainId, hook)
//   message  Width(bytes32 pool,int24 width,address sender,uint256 nonce,uint256 deadline)
//   digest   keccak256("\x19\x01" || domainSeparator || hashStruct(message))
//
// The curator signs a WIDTH, never ticks: where the range sits is placed by the hook from what the pool holds (plan 16, D2). The nonce is the
// pool's book.nonce at the time of signing; a signed width is used once. `sender` is who may send it: the zero address lets anyone send it,
// any other address only that one (audit A6: nobody can lift a signed width out of the mempool and send it first). extend/tests/sign.test.ts
// reads both type strings from Intents.sol and checks that these types give the same type hashes and the same digest.

import { hashDomain, hashTypedData, parseSignature, type Address, type Hex } from "viem";
import type { Eip1193 } from "../lib/kit/wallet";

export const WIDTH_TYPES = {
  Width: [
    { name: "pool", type: "bytes32" },
    { name: "width", type: "int24" },
    { name: "sender", type: "address" },
    { name: "nonce", type: "uint256" },
    { name: "deadline", type: "uint256" },
  ],
} as const;

export type WidthMessage = { pool: Hex; width: number; sender: Address; nonce: bigint; deadline: bigint };

export function widthTypedData(chainId: number, hook: Address, message: WidthMessage) {
  return {
    domain: { name: "Mandate", version: "1", chainId, verifyingContract: hook },
    types: WIDTH_TYPES,
    primaryType: "Width" as const,
    message,
  };
}

export const widthDigest = (chainId: number, hook: Address, message: WidthMessage): Hex => hashTypedData(widthTypedData(chainId, hook, message));

/** The exact JSON the wallet is asked to sign (eth_signTypedData_v4 wants numbers as decimal strings). */
export function typedDataJson(chainId: number, hook: Address, message: WidthMessage): string {
  const t = widthTypedData(chainId, hook, message);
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
      message: { pool: message.pool, width: message.width, sender: message.sender, nonce: message.nonce.toString(), deadline: message.deadline.toString() },
    },
    null,
    2,
  );
}

/** Asks the wallet to sign exactly the JSON above. Nothing is sent to the chain here: a signature is only a message until someone sends steer. */
export async function signWidth(provider: Eip1193, signer: Address, chainId: number, hook: Address, message: WidthMessage): Promise<Hex> {
  return (await provider.request({ method: "eth_signTypedData_v4", params: [signer, typedDataJson(chainId, hook, message)] })) as Hex;
}

// JOIN WITH A STOCK TOKEN, ENTER WITH PERMIT (EIP-2612): the person signs, free and off chain, that StockGate may take exactly the amount
// typed of the token, and StockGate.enterWithPermit uses that signature in the ONE transaction that joins. The domain is the token's own,
// read from its eip712Domain() (EIP-5267) and used only when it hashes to the token's own DOMAIN_SEPARATOR() (lens.ts permitDomainOf).

export const PERMIT_TYPES = {
  Permit: [
    { name: "owner", type: "address" },
    { name: "spender", type: "address" },
    { name: "value", type: "uint256" },
    { name: "nonce", type: "uint256" },
    { name: "deadline", type: "uint256" },
  ],
} as const;

export type PermitDomain = { name: string; version: string; chainId: number; verifyingContract: Address };
export type PermitMessage = { owner: Address; spender: Address; value: bigint; nonce: bigint; deadline: bigint };

export const permitDomainSeparator = (d: PermitDomain): Hex =>
  hashDomain({ domain: { ...d, chainId: BigInt(d.chainId) }, types: { EIP712Domain: [{ name: "name", type: "string" }, { name: "version", type: "string" }, { name: "chainId", type: "uint256" }, { name: "verifyingContract", type: "address" }] } });

export const permitDigest = (d: PermitDomain, m: PermitMessage): Hex => hashTypedData({ domain: d, types: PERMIT_TYPES, primaryType: "Permit", message: m });

/** The exact JSON the wallet is asked to sign for a permit. */
export function permitJson(d: PermitDomain, m: PermitMessage): string {
  return JSON.stringify({
    types: {
      EIP712Domain: [
        { name: "name", type: "string" },
        { name: "version", type: "string" },
        { name: "chainId", type: "uint256" },
        { name: "verifyingContract", type: "address" },
      ],
      ...PERMIT_TYPES,
    },
    domain: d,
    primaryType: "Permit",
    message: { owner: m.owner, spender: m.spender, value: m.value.toString(), nonce: m.nonce.toString(), deadline: m.deadline.toString() },
  });
}

/** Asks the wallet to sign the permit. Nothing is sent: the signature goes into StockGate.enterWithPermit, which the person then sends. */
export async function signPermit(provider: Eip1193, d: PermitDomain, m: PermitMessage): Promise<{ deadline: bigint; v: number; r: Hex; s: Hex }> {
  const sig = (await provider.request({ method: "eth_signTypedData_v4", params: [m.owner, permitJson(d, m)] })) as Hex;
  const p = parseSignature(sig);
  const v = p.v !== undefined ? Number(p.v) : 27 + (p.yParity ?? 0);
  return { deadline: m.deadline, v, r: p.r, s: p.s };
}

/** Why "Sign in my wallet" is grey, in words, first reason first; null when it can be pressed. The page shows it under the button, so a grey
 *  button never stands silent (extend/press-every-button.mjs presses every button and fails a grey one with nothing beside it). */
export function signIdle(s: { live: boolean; account: string | null; hasMessage: boolean; fits: boolean; chainName: string }): string | null {
  if (!s.live) return null; // a sample says so in its own tag
  if (!s.account) return `Connect the curator's wallet on ${s.chainName} to sign.`;
  if (!s.hasMessage) return "Type a width in whole ticks and the minutes it stays good; a sender must be a full 0x address or blank.";
  if (!s.fits) return "Pick a width the pool allows (the range shown above): the hook would refuse any other.";
  return null;
}
