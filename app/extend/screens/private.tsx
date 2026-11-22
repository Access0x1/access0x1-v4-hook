"use client";

// THE PRIVATE PAGE (plan 08 part S): sealed swaps for World-verified people, through PrivateSwap beside the hook. Plain words only: people read this page.
// The record's `privateSwap` is the one flag. While it is null the page says "Private swaps are not open yet" and offers nothing to press. When it is set,
// the page reads the contract's hook() at one block and says it is open only when that equals the record's hook; any other answer, or no answer, is "not open".
// Binding a wallet needs this network's issuer (the same one as the human badge), so nothing here can be pressed before that is live either.

import { useEffect, useState } from "react";
import { Banner } from "../../components/kit/banner";
import { mandate, type MandateRecord } from "../deployment";
import { deskHookOf, head, lensClient, type Reader } from "../lens";
import { PageFrame } from "../components/frame";

export const PRIVATE_WORDS = {
  title: "Pay privately",
  lead: "Only verified people can use this. Your payment stays hidden until it goes through.",
  notYet: "Private swaps are not open yet.",
} as const;

export type DeskCheck = { open: boolean; says: string; block: bigint | null };

/** Open only when the record names a desk and the desk says its hook is the record's hook. */
export async function deskCheck(rec: MandateRecord, c: Reader): Promise<DeskCheck> {
  if (!rec.privateSwap || !rec.hook) return { open: false, says: PRIVATE_WORDS.notYet, block: null };
  try {
    const block = (await head(c)).value.number;
    const hook = (await deskHookOf(rec.privateSwap, block, c)).value;
    if (hook.toLowerCase() !== rec.hook.toLowerCase()) return { open: false, says: `${PRIVATE_WORDS.notYet} (the private-swap contract on ${rec.chainName} belongs to another hook.)`, block };
    return { open: true, says: `Open on ${rec.chainName}.`, block };
  } catch {
    return { open: false, says: `${PRIVATE_WORDS.notYet} (${rec.chainName} could not be read just now.)`, block: null };
  }
}

export function PrivatePage({ rec = mandate, start }: { rec?: MandateRecord; start?: DeskCheck }) {
  const [check, setCheck] = useState<DeskCheck>(start ?? { open: false, says: PRIVATE_WORDS.notYet, block: null });
  useEffect(() => {
    if (start || !rec.privateSwap) return;
    let live = true;
    deskCheck(rec, lensClient()).then((r) => live && setCheck(r));
    return () => {
      live = false;
    };
  }, [rec, start]);

  return (
    <PageFrame title={PRIVATE_WORDS.title} lead={PRIVATE_WORDS.lead}>
      <Banner tone={check.open ? "info" : "warn"} title={check.open ? "Open" : "Not open yet"}>
        {check.says}
        {check.open && " Verifying your wallet opens when this network's verification is live."}
      </Banner>

      <section className="stack">
        <h2>What stays hidden, and what does not</h2>
        <ul>
          <li>Before it goes through, nobody can see which coins, how much, or who gets paid.</li>
          <li>After it goes through, it is on the public record like any payment: the amounts, who paid and who was paid.</li>
          <li>We never learn your name. Verifying with World App shows you are one real person, not who you are.</li>
        </ul>
      </section>

      <section className="stack">
        <h2>How it works</h2>
        <ol>
          <li>Verify once with World App. One person gets one private pass, whichever wallet they use.</li>
          <li>Seal your payment. Only a fingerprint of it goes out, nothing anyone can read.</li>
          <li>A moment later, send it. It goes through with at least the amount you set, or not at all.</li>
        </ol>
      </section>

      <section className="stack">
        <h2>If someone misuses it</h2>
        <p>
          If someone uses it to move stolen money, our Safe can stop that person from paying privately again, on every wallet they have. They are never named, and
          their money is never held: they can still pay in the ordinary way and take their money out of the pool at any time.
        </p>
        <p className="muted">Stock Tokens on Robinhood Chain: only people allowed to hold them can pay privately with them.</p>
      </section>
    </PageFrame>
  );
}
