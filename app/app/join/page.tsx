import type { Metadata } from "next";
import Link from "next/link";
import { JoinSample, SAMPLE_JOIN_BUSINESS } from "../../components/kit/demos/join";
import { SampleTag } from "../../components/kit/sample-tag";
import { JOIN_BUSINESS_PARAM, JOIN_STATES, cameByCode, isJoinSlug, type JoinState } from "../../lib/join";

// The join page is reached only by a business's join code, so it is not in the header or in any area (lib/areas.ts lists five customer pages and no more): like /claim and /verify it belongs to no area.
// It is not indexed. Its address carries ?business=<slug> and, from the code, ?ref=qr.
export const metadata: Metadata = { title: "Join", robots: { index: false, follow: false } };

type Props = { searchParams: Promise<Record<string, string | string[] | undefined>> };

const first = (value: string | string[] | undefined): string | undefined => (Array.isArray(value) ? value[0] : value);
const isState = (value: string | undefined): value is JoinState => (JOIN_STATES as readonly string[]).includes(value ?? "");

// WHERE A JOIN CODE LEADS. In an app this page looks the business up by its slug and answers "not available" for a business that is missing, private or mistyped alike. Here there is no backend, so the page
// shows one made-up business: any other slug in the address is the "not available" answer, and ?state= picks which of the card's states to look at. Everything on it is a sample and says so.
export default async function Join({ searchParams }: Props) {
  const query = await searchParams;
  const slug = first(query[JOIN_BUSINESS_PARAM]);
  const asked = first(query.state);
  const unknownBusiness = slug !== undefined && (slug !== SAMPLE_JOIN_BUSINESS.slug || !isJoinSlug(slug));
  const state: JoinState = unknownBusiness ? "not-open" : isState(asked) ? asked : "signed-out";
  return (
    <div className="join-page">
      <p>
        <SampleTag />
      </p>
      <JoinSample key={state} state={state} />
      {cameByCode(query) && (
        <p className="hint" role="note">
          The address carries ?ref=qr, so a business&apos;s page insights would count this visit as a scan of its code.
        </p>
      )}
      <details className="join-states">
        <summary>See the other states of this page</summary>
        <ul>
          {JOIN_STATES.filter((s) => s !== "joining").map((s) => (
            <li key={s}>
              <Link href={`/join?state=${s}`} aria-current={s === state ? "page" : undefined}>
                {s === "not-open" ? "not-open (any other ?business= too)" : s}
              </Link>
            </li>
          ))}
        </ul>
      </details>
    </div>
  );
}
