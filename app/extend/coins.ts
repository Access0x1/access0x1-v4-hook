// THE COINS IN PLAIN WORDS: what each coin of a pool is and, on the test network only, where a person gets some for free. On Unichain Sepolia
// the coins are test coins: none of them has any value. The links were opened and read on 2026-11-20 (Unichain's docs moved to
// developers.uniswap.org that year; the old docs.unichain.org addresses now land on a general page). Circle's testnet USDC on chain 1301 was
// read on chain: symbol USDC, 6 decimals. On Base, Unichain and Ethereum (the network switch, extend/net.ts) the coins are real money: the
// words say so, and there is no faucet to link to.

import { getAddress, type Address } from "viem";
import { NETWORK, isTestChain } from "./deployment";

export const CIRCLE_TEST_USDC: Address = "0x31d0220469e10c4E71834a79b1f276d740d3768F";

export const GET_COINS = {
  ethFaucets: "https://developers.uniswap.org/docs/unichain/tools/faucets",
  ethBridge: "https://developers.uniswap.org/docs/unichain/getting-started/get-funds-on-unichain",
  usdcFaucet: "https://faucet.circle.com",
} as const;

export type CoinLink = { label: string; href: string };
export type CoinWords = { name: string; what: string; get: CoinLink[] };

const ZERO = "0x0000000000000000000000000000000000000000";

/** What a pool's coin is, for a person who has never held it, on the network of `chain` (this load's, unless a test names another). */
export function coinWords(currency: Address, symbol: string, chain: { chainId: number; chainName: string } = NETWORK): CoinWords {
  const a = getAddress(currency);
  if (!isTestChain(chain.chainId))
    return a === ZERO
      ? { name: "ETH", what: `ETH on ${chain.chainName}: real money. It also pays the network fee of every transaction, so keep a little.`, get: [] }
      : { name: symbol, what: `${symbol} on ${chain.chainName}, real money: a coin of this pool at ${a}.`, get: [] };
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
