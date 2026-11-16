import { afterEach, describe, expect, it, vi } from "vitest";

import { POST } from "../app/api/card/route";
import { CARD_PRICE, SEBASTN_API, cardCheckout, paidRoute } from "../lib/kit/api";
import { BASE_SEPOLIA } from "../lib/x402";

const json = (body: unknown, status = 200) => (async () => new Response(JSON.stringify(body), { status })) as unknown as typeof fetch;
const req = { merchant: "acct_123456", success: "https://app.example/api", cancel: "https://app.example/api" };

afterEach(() => vi.unstubAllEnvs());

describe("the card door", () => {
  it("asks SebasTN for a checkout at the fixed price and returns its link", async () => {
    const seen: { url?: string; body?: Record<string, unknown> } = {};
    const fetchImpl = (async (url: string, init: RequestInit) => {
      seen.url = url;
      seen.body = JSON.parse(init.body as string);
      return new Response(JSON.stringify({ url: "https://checkout.stripe.com/c/pay/cs_test_1" }));
    }) as unknown as typeof fetch;
    expect(await cardCheckout(req, fetchImpl)).toEqual({ url: "https://checkout.stripe.com/c/pay/cs_test_1" });
    expect(seen.url).toBe(`${SEBASTN_API}/api/os/checkout`);
    expect(seen.body).toMatchObject({ amount: CARD_PRICE, currency: "USD", mode: "payment", merchant: "acct_123456", success: req.success, cancel: req.cancel });
  });

  it("refuses a link that is not https, passes on SebasTN's own message, and says plainly when there is no answer", async () => {
    await expect(cardCheckout(req, json({ url: "http://insecure.example" }))).rejects.toThrow(/did not return a checkout link/);
    await expect(cardCheckout(req, json({ url: "javascript:alert(1)" }))).rejects.toThrow(/did not return a checkout link/);
    await expect(cardCheckout(req, json({ message: "This merchant hasn't enabled payments yet." }))).rejects.toThrow(/hasn't enabled payments/);
    await expect(cardCheckout(req, (async () => new Response("not json", { status: 502 })) as unknown as typeof fetch)).rejects.toThrow(/did not return/);
  });

  it("needs a merchant id and web addresses to come back to, and takes no price from the request", async () => {
    await expect(cardCheckout({ ...req, merchant: "" })).rejects.toThrow(/merchant id/);
    await expect(cardCheckout({ ...req, merchant: "has space" })).rejects.toThrow(/merchant id/);
    await expect(cardCheckout({ ...req, success: "javascript:x" })).rejects.toThrow(/web addresses/);
    expect(Object.keys(req)).not.toContain("amount"); // the request type has no amount: the price is CARD_PRICE
  });

  it("the route answers 502 with a plain message when no merchant is set, and never reaches the network", async () => {
    vi.stubEnv("NEXT_PUBLIC_SEBASTN_MERCHANT", "");
    const fetchSpy = vi.spyOn(globalThis, "fetch");
    const res = await POST(new Request("http://localhost:3000/api/card", { method: "POST" }));
    expect(res.status).toBe(502);
    expect(((await res.json()) as { error: string }).error).toMatch(/merchant id/);
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(fetchSpy).not.toHaveBeenCalled();
    fetchSpy.mockRestore();
  });
});

describe("the paid route as configured", () => {
  it("is on a test network and unpaid until X402_PAY_TO is set", () => {
    expect(paidRoute({})).toMatchObject({ path: "/api/x402/hello", price: "$0.01", network: BASE_SEPOLIA, payTo: null });
    expect(paidRoute({ X402_PAY_TO: "0x1111111111111111111111111111111111111111" }).payTo).toBe("0x1111111111111111111111111111111111111111");
  });
});
