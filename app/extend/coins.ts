// THE COINS IN PLAIN WORDS: what each coin of a pool is and where a person gets some for free. Test coins only (Unichain Sepolia): none of
// them has any value. The links were opened and read on 2026-11-20 (Unichain's docs moved to developers.uniswap.org that year; the old
// docs.unichain.org addresses now land on a general page). Circle's testnet USDC on chain 1301 was read on chain: symbol USDC, 6 decimals.

import { getAddress, type Address } from "viem";

export const CIRCLE_TEST_USDC: Address = "0x31d0220469e10c4E71834a79b1f276d740d3768F";

export const GET_COINS = {
  ethFaucets: "https://developers.uniswap.org/docs/unichain/tools/faucets",
  ethBridge: "https://developers.uniswap.org/docs/unichain/getting-started/get-funds-on-unichain",
  usdcFaucet: "https://faucet.circle.com",
} as const;

export type CoinLink = { label: string; href: string };
export type CoinWords = { name: string; what: string; get: CoinLink[] };

const ZERO = "0x0000000000000000000000000000000000000000";

/** What a pool's coin is, for a person who has never held it. */
export function coinWords(currency: Address, symbol: string): CoinWords {
  const a = getAddress(currency);
  if (a === ZERO)
    return {
      name: "ETH",
      what: "Test ETH on Unichain Sepolia, Unichain's test network. It has no value. It also pays the network fee of every transaction, so keep a little.",
      get: [
        { label: "Free test ETH (Unichain's list of faucets)", href: GET_COINS.ethFaucets },
        { label: "Bring Sepolia ETH over (Unichain's guide)", href: GET_COINS.ethBridge },
      ],
    };
  if (a === getAddress(CIRCLE_TEST_USDC))
    return {
      name: "USDC",
      what: "Circle's test USDC on Unichain Sepolia: a test dollar with no value.",
      get: [{ label: "Free test USDC from Circle (pick Unichain Sepolia)", href: GET_COINS.usdcFaucet }],
    };
  return { name: symbol, what: `${symbol} is a coin of this pool at ${a}.`, get: [] };
}
