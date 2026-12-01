"use client";

// THE PRIVATE PAGE (plan 08 part S): sealed swaps for World-verified people, through PrivateSwap beside the hook. Plain words only: people read this page.
// The record's `privateSwap` is the one flag. A load on a network whose record names none says where Pay privately runs (part-elsewhere.tsx)
// and offers nothing to press. Where it is set, the page says it is reading, then reads the contract's hook() at one block and says it is
// open only when that equals the record's hook; any other answer, or no answer, is said as what was read (DESK_WORDS).
// Binding a wallet needs this network's issuer (the same one as the human badge), so nothing here can be pressed before that is live either.

import { useEffect, useMemo, useState } from "react";
import { Banner } from "../../components/kit/banner";
import { NETWORKS, recordFor, type MandateRecord } from "../deployment";
import { NETS, withNet, type NetKey } from "../net";
import { deskHookOf, head, lensClient, type Reader } from "../lens";
import { PageFrame } from "../components/frame";
import { useLoadNet } from "../components/net-link";
import { PartElsewhere } from "../components/part-elsewhere";
import { at, humanNets, privateNets, privateOpen } from "../components/site";

export const PRIVATE_WORDS = {
  title: "Pay privately",
  lead: "Only verified people can use this. Your payment stays hidden until it goes through.",
} as const;

/** What the desk check read, said in plain words (fix round, 2026-12-01: each answer says what was read). */
export const DESK_WORDS = {
  noDesk: (chain: string) => `The record for ${chain} names no private-swap contract, so there is nothing to press here.`,
  otherHook: (chain: string) => `The private-swap contract on ${chain} answered that it belongs to another hook, so there is nothing to press here.`,
  noAnswer: (chain: string) => `The private-swap contract on ${chain} did not answer this read. Reload to read it again.`,
  noHook: (chain: string) => `The record for ${chain} names no hook, so there is nothing to press here.`,
} as const;

/** Where a person verifies for this record's network: the Verified humans page of that same network, when it has one (a link that
 *  names that network, never this load's); null where the network has no human check. */
export const verifyWhere = (rec: MandateRecord, nets: readonly NetKey[] = humanNets()): { net: NetKey; href: string } | null => {
  const net = nets.find((k) => NETWORKS[k].chainId === rec.chainId) ?? null;
  return net ? { net, href: withNet(at("/human/"), net) } : null;
};

export type DeskCheck = { open: boolean; title: string; says: string; block: bigint | null };

/** Open only when the record names a desk and the desk says its hook is the record's hook. */
export async function deskCheck(rec: MandateRecord, c: Reader): Promise<DeskCheck> {
  if (!rec.privateSwap) return { open: false, title: "No contract", says: DESK_WORDS.noDesk(rec.chainName), block: null };
  if (!rec.hook) return { open: false, title: "No hook", says: DESK_WORDS.noHook(rec.chainName), block: null };
  try {
    const block = (await head(c)).value.number;
    const hook = (await deskHookOf(rec.privateSwap, block, c)).value;
    if (hook.toLowerCase() !== rec.hook.toLowerCase()) return { open: false, title: "Another hook", says: DESK_WORDS.otherHook(rec.chainName), block };
    return { open: true, title: "Open", says: `Open on ${rec.chainName}.`, block };
  } catch {
    return { open: false, title: "No answer", says: DESK_WORDS.noAnswer(rec.chainName), block: null };
  }
}

/** THE PAGE OF THIS LOAD'S NETWORK (second review of the switch, 2026-12-01): the record of the network this load picked (the test
 *  network's while built and hydrating), or `rec` when one is given. Only a network whose record names a privateSwap draws the desk; any
 *  other says where Pay privately runs, with a link to it (components/part-elsewhere.tsx). */
export function PrivatePage({ rec, start, verifyNets }: { rec?: MandateRecord; start?: DeskCheck; verifyNets?: readonly NetKey[] }) {
  const net = useLoadNet() ?? "test";
  const loaded = useMemo(() => recordFor(net), [net]);
  const r = rec ?? loaded;
  const here: NetKey = rec ? (NETS.find((k) => NETWORKS[k].chainId === rec.chainId) ?? "test") : net;
  if (!privateOpen(r)) return <PartElsewhere title={PRIVATE_WORDS.title} path="/private/" here={here} nets={privateNets()} />;
  return <PrivateDesk rec={r} start={start} verifyNets={verifyNets} />;
}

function PrivateDesk({ rec, start, verifyNets }: { rec: MandateRecord; start?: DeskCheck; verifyNets?: readonly NetKey[] }) {
  // until the desk is read, the page says it is reading it; after, it says what the read answered (DESK_WORDS)
  const [check, setCheck] = useState<DeskCheck | null>(start ?? null);
  const where = verifyWhere(rec, verifyNets);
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
      {check === null ? (
        <Banner tone="info" title="Checking">
          {`Reading the private-swap contract on ${rec.chainName}.`}
        </Banner>
      ) : (
        <Banner tone={check.open ? "info" : "warn"} title={check.title}>
          {check.says}
          {check.open && where && (
            <>
              {" Verify once with World App on the "}
              <a href={where.href} data-net={where.net} data-verify-link="true">
                Verified humans page
              </a>
              {"."}
            </>
          )}
        </Banner>
      )}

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
