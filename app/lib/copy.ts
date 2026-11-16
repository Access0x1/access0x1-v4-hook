// WHAT THE PAGES MAY SAY ABOUT MONEY, built from what the chain says, never typed from memory. A sentence about where money goes is a claim;
// this file is where it is made, so one test can hold it to the two facts it depends on: whether the router keeps payments in lanes, and the
// platform fee. (Found 2026-11-15: the Pay page said "the router keeps none ... in the same transaction", but on the recorded test router the
// money waits in the merchant's lane until the merchant claims it, and the router takes its fee first: $1.00 paid, 0.990298 USDC received.)

/** Basis points as a percentage a person reads: 100 is "1%", 250 is "2.5%", 25 is "0.25%". */
export function percentOf(bps: number): string {
  const value = bps / 100;
  return `${Number.isInteger(value) ? value.toFixed(0) : value.toFixed(2).replace(/0+$/, "").replace(/\.$/, "")}%`;
}

/**
 * The note under the pay button.
 *   lanes   true when the recorded router keeps payments in lanes (PaymentLanes is on): the merchant claims them.
 *   feeBps  the router's platform fee as it reads it now, or null when it could not be read (then no number is said).
 */
export function payNote(args: { lanes: boolean; feeBps: number | null }): string {
  const fee = args.feeBps === null ? "its platform fee first" : `its platform fee first (${percentOf(args.feeBps)}, unless a rule of its own applies to this merchant)`;
  return args.lanes
    ? `On this network the router keeps the merchant's money in a lane until the merchant claims it (Merchant, then Payouts, then Claim). It takes ${fee}.`
    : `The money goes to the merchant's payout address in the same transaction; the router holds none of it. It takes ${fee}.`;
}
