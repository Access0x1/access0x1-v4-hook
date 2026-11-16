// The one line every page shows: is the kit record what the chain says, is this copy the pinned release, was the release reviewed or
// revoked. Three chips, each an ICON and WORDS (never colour alone). A difference is an alert; "could not be checked" is never shown as OK.
// The words are short on purpose: the three chips and the link fit one row, so the row has the same height as its skeleton when the answer
// arrives (the Details page says what a draft is). It is streamed: the page paints with a skeleton of this shape (components/skeletons.tsx)
// and this takes its place when the chain has answered, so the status never holds the page back (the Doherty threshold).

import Link from "next/link";
import type { IconName } from "../lib/design";
import { selfStatus } from "../lib/status";
import { Icon } from "./icons";

type Tone = "ok" | "bad" | "unknown";
const ICON: Record<Tone, IconName> = { ok: "check", bad: "alert", unknown: "help" };

const RECORD = { matches: "matches the chain", mismatch: "DIFFERS from the chain", unknown: "could not be checked" } as const;
const RECORD_TONE: Record<keyof typeof RECORD, Tone> = { matches: "ok", mismatch: "bad", unknown: "unknown" };
const TREE = { match: "is the pinned release", differs: "DIFFERS from the pinned release", draft: "is a draft", unreadable: "could not be checked" } as const;
const TREE_TONE: Record<keyof typeof TREE, Tone> = { match: "ok", differs: "bad", draft: "unknown", unreadable: "unknown" };
const REVIEW_TONE = { reviewed: "ok", revoked: "bad", unreviewed: "unknown", unknown: "unknown" } as const satisfies Record<string, Tone>;

export async function StatusLine() {
  const s = await selfStatus();
  const bad = s.record.status === "mismatch" || s.tree.state === "differs" || s.review.status === "revoked";
  const chips: { label: string; words: string; tone: Tone }[] = [
    { label: "Kit record", words: RECORD[s.record.status], tone: RECORD_TONE[s.record.status] },
    { label: "This copy", words: TREE[s.tree.state], tone: TREE_TONE[s.tree.state] },
    { label: "Review", words: s.review.status, tone: REVIEW_TONE[s.review.status] },
  ];
  return (
    <div className="status" role={bad ? "alert" : "status"} data-record={s.record.status} data-tree={s.tree.state} data-review={s.review.status}>
      {chips.map((chip) => (
        <span key={chip.label} className="chip" data-state={chip.tone}>
          <Icon name={ICON[chip.tone]} size={15} />
          <strong>{chip.label}:</strong> {chip.words}
        </span>
      ))}
      <Link href="/verify">Details</Link>
    </div>
  );
}
