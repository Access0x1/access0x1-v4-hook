"use client";

// THE RECORD CHECK OF THE POT, THE JAR AND THE FLOOR SALE, run once when a page that shows them opens (plan 13 part M3): every contract the
// record names is read at one block and checked by extend/record.ts. Until the check passes, a page shows the check's sentence and no
// button of theirs; extend/calls.ts refuses their calls without a passed check anyway. A network failure is "not read", never a mismatch.

import { useEffect, useState } from "react";
import { PART_R, readable, type DrawRecord, type MandateRecord } from "./deployment";
import { drawCheckOf, drawClient, head, partROf, type PartRReader } from "./lens";
import { checkDraw, checkPartR, type DrawCheck, type DrawRead, type PartRCheck, type PartRRead } from "./record";
import { problemOf } from "./use-account";

export type PartRState = { check: PartRCheck; read: PartRRead | null; block: bigint | null; checking: boolean; problem: string | null };

/** Does the record name any of them? Only then is anything read. */
export const namesPartR = (rec: MandateRecord): boolean => PART_R.some((n) => (n === "tipJar" ? rec.tipJar !== null : rec[n] !== null));

/** The state before any read: checking when there is something to check, otherwise the record's own answer (nothing named). */
export function startOf(rec: MandateRecord): PartRState {
  return { check: checkPartR(rec, null), read: null, block: null, checking: readable(rec) && namesPartR(rec), problem: null };
}

/** One check, at the head block: the state a page shows after it. Exported for the tests, which give it a made-up chain. */
export async function runCheck(rec: MandateRecord, block: () => Promise<bigint>, reader?: PartRReader): Promise<PartRState> {
  try {
    const b = await block();
    const r = await partROf(rec, b, reader);
    return { check: checkPartR(rec, r.value), read: r.value, block: b, checking: false, problem: null };
  } catch (e) {
    return { ...startOf(rec), checking: false, problem: problemOf(e) };
  }
}

export function usePartR(rec: MandateRecord): PartRState {
  const [state, setState] = useState<PartRState>(() => startOf(rec));
  useEffect(() => {
    if (!readable(rec) || !namesPartR(rec)) return;
    let gone = false;
    void runCheck(rec, async () => (await head()).value.number).then((s) => !gone && setState(s));
    return () => {
      gone = true;
    };
  }, [rec]);
  return state;
}

/** The one sentence a page shows about them: nothing named, checking, not read, a mismatch, or checked. */
export function partRSentence(s: PartRState, chainName: string): { live: boolean; tone: "info" | "warn"; words: string } {
  if (s.check.named.length === 0) return { live: false, tone: "info", words: `Not on ${chainName} yet: this network's record names none of these contracts, so there is nothing to press here.` };
  if (s.problem) return { live: false, tone: "warn", words: `The chain was not read (${s.problem}), so none of this is shown. Load the page again.` };
  if (s.checking) return { live: false, tone: "info", words: "Checking these contracts on the chain before anything is shown…" };
  if (!s.check.live) return { live: false, tone: "warn", words: "These contracts do not match this network's record, so none of them is shown and nothing can be sent to them." };
  return { live: true, tone: "info", words: `Checked on the chain at block ${s.block?.toString()}: every contract here is the one the record names.` };
}

// THE CHECK OF THE DAILY DRAW ON ETHEREUM (plan 08 R4, gate G-D4): the draw record's jar, read on Ethereum at its head block once the page
// opens (record.ts checkDraw). The page shows nothing of the jar and sends nothing to it until the check is READY.

export type DrawState = { check: DrawCheck; read: DrawRead | null; block: bigint | null; checking: boolean; problem: string | null };

export function drawStartOf(rec: DrawRecord): DrawState {
  return { check: checkDraw(rec, null), read: null, block: null, checking: rec.tipJar !== null, problem: null };
}

/** One check of the draw, at the block given: the state the page shows after it. Exported for the tests, which give it a made-up chain. */
export async function runDrawCheck(rec: DrawRecord, block: () => Promise<bigint>, reader?: PartRReader): Promise<DrawState> {
  try {
    const b = await block();
    const r = await drawCheckOf(rec, b, reader);
    return { check: checkDraw(rec, r.value), read: r.value, block: b, checking: false, problem: null };
  } catch (e) {
    return { ...drawStartOf(rec), checking: false, problem: problemOf(e) };
  }
}

/** `given`: a check already made (the page's own `given`), used as it is and never read again. */
export function useDrawCheck(rec: DrawRecord, given?: DrawState): DrawState {
  const [state, setState] = useState<DrawState>(() => given ?? drawStartOf(rec));
  useEffect(() => {
    if (given || !rec.tipJar) return;
    let gone = false;
    void runDrawCheck(rec, async () => (await head(drawClient())).value.number).then((s) => !gone && setState(s));
    return () => {
      gone = true;
    };
  }, [rec]);
  return state;
}
