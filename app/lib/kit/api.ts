// THE API DOOR: HTTP routes that take payment without a wallet in the page.
//
//   /api/x402/hello   pay per call (x402 v2): an agent or any x402 client pays USDC per request; the payment is settled
//                     only AFTER the route has answered (see app/api/x402/hello/route.ts and lib/x402.ts)
//   /api/card         a card checkout link through SebasTN: the route asks SebasTN for a hosted checkout and returns its
//                     link. Creating the link charges nothing; the person pays on the hosted page.
//
// Each route's price and payee are set here and in the environment, never taken from the request.

import { payTo, x402Network } from "../x402";

export const PAID_ROUTE = { path: "/api/x402/hello", price: "$0.01", description: "One hello" } as const;
/** The price the card route asks for, in dollars. Fixed here: the request cannot change it. */
export const CARD_PRICE = "5.00";
export const SEBASTN_API = "https://sebastn.com";

type Env = Record<string, string | undefined>;

/** The paid route as configured: where it is, its price, the network and who is paid (null until X402_PAY_TO is set). */
export function paidRoute(env: Env = process.env) {
  return { ...PAID_ROUTE, network: x402Network(env), payTo: payTo(env) };
}

export type CardRequest = { merchant: string; order?: string; success: string; cancel: string };

const isHttp = (u: string) => {
  try {
    return ["https:", "http:"].includes(new URL(u).protocol);
  } catch {
    return false;
  }
};

/** Asks SebasTN for a hosted checkout for CARD_PRICE and returns its link. Throws with a plain message on any failure. */
export async function cardCheckout(req: CardRequest, fetchImpl: typeof fetch = fetch): Promise<{ url: string }> {
  if (!/^[A-Za-z0-9_-]{3,80}$/.test(req.merchant)) throw new Error("The card route needs your SebasTN merchant id (NEXT_PUBLIC_SEBASTN_MERCHANT).");
  if (!isHttp(req.success) || !isHttp(req.cancel)) throw new Error("The return addresses must be web addresses.");
  const res = await fetchImpl(`${SEBASTN_API}/api/os/checkout`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ amount: CARD_PRICE, currency: "USD", mode: "payment", interval: "month", merchant: req.merchant, order: req.order ?? "", label: "Pay", success: req.success, cancel: req.cancel }),
    signal: AbortSignal.timeout(10_000),
  });
  const body = (await res.json().catch(() => null)) as { url?: unknown; message?: unknown } | null;
  if (typeof body?.url === "string" && body.url.startsWith("https://")) return { url: body.url };
  throw new Error(typeof body?.message === "string" ? body.message : "SebasTN did not return a checkout link.");
}
