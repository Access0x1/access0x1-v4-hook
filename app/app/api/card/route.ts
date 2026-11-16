// The card door: asks SebasTN for a hosted checkout for the fixed price in lib/kit/api.ts and returns its link.
// Creating the link charges nothing; the person pays on the hosted page. The request cannot change the price or the payee.

import { NextResponse } from "next/server";
import { cardCheckout } from "../../../lib/kit/api";

export async function POST(request: Request): Promise<Response> {
  const merchant = process.env.NEXT_PUBLIC_SEBASTN_MERCHANT ?? "";
  const back = new URL("/api", request.url).toString();
  try {
    return NextResponse.json(await cardCheckout({ merchant, success: back, cancel: back }), { headers: { "Cache-Control": "no-store" } });
  } catch (e) {
    return NextResponse.json({ error: e instanceof Error ? e.message : "Card checkout is not available." }, { status: 502, headers: { "Cache-Control": "no-store" } });
  }
}
