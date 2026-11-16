import { Suspense } from "react";
import { PanelSkeleton } from "../../components/skeletons";
import { record } from "../../lib/chain";
import { CHECK_GROUPS, stagger } from "../../lib/design";
import { selfStatus } from "../../lib/status";

export const dynamic = "force-dynamic";

const MARK = { ok: "OK", mismatch: "DIFFERS", unknown: "UNKNOWN" } as const;
const TONE = { ok: "ok", mismatch: "bad", unknown: "unknown" } as const;
const GLYPH = { ok: "✓", bad: "!", unknown: "?" } as const;
const css = (style: object) => style as React.CSSProperties;

// VERIFY: the page checks itself (its files against the pinned release), the kit record against the chain, and the review.
// The heading and the explanation paint at once; the checks stream in behind a skeleton (the Doherty threshold), because they read the chain.
export default function Verify() {
  return (
    <>
      <h1>Verify</h1>
      <p className="lead">Check this copy against its release, and the kit it calls against the chain.</p>
      <p className="muted">
        This page is a convenience, not the proof: a copy that was altered could alter this check too. The proof is <code>npm run verify</code> on a clean copy,
        which prints the same hash from the same file list.
      </p>
      <Suspense fallback={<PanelSkeleton label="Checking this copy and the chain" />}>
        <Results />
      </Suspense>
    </>
  );
}

async function Results() {
  const s = await selfStatus();
  const t = s.tree;
  const checks = s.record.checks;
  const byId = new Map(checks.map((c) => [c.id, c]));
  // Miller: the checks are read in groups of at most five, in the order a person reads them. A check that no group names is never hidden: it gets a group of its own.
  const named = new Set(CHECK_GROUPS.flatMap((g) => g.checks));
  const rest = checks.filter((c) => !named.has(c.id)).map((c) => c.id);
  const groups = [...CHECK_GROUPS, ...(rest.length ? [{ id: "other", title: "Other", checks: rest }] : [])]
    .map((g) => ({ ...g, rows: g.checks.map((id) => byId.get(id)).filter((c) => c !== undefined) }))
    .filter((g) => g.rows.length > 0);
  const okCount = checks.filter((c) => c.state === "ok").length;

  return (
    <div className="stagger">
      <section className="panel" style={css(stagger(0))}>
        <h2>This copy</h2>
        <p className={t.state === "differs" ? "notice bad" : undefined}>{t.detail}</p>
        <dl className="facts">
          <dt>Tree hash of the files on disk{t.files ? ` (${t.files} files)` : ""}</dt>
          <dd>{t.computed ? <code>{t.computed}</code> : "not computed"}</dd>
          <dt>Pinned release</dt>
          <dd>{t.pinned ? <code>{t.pinned}</code> : "none: this copy is a draft"}</dd>
        </dl>
        {t.state === "differs" && (
          <ul>
            {t.changed?.map((p) => (
              <li key={`c-${p}`}>
                changed: <code>{p}</code>
              </li>
            ))}
            {t.missing?.map((p) => (
              <li key={`m-${p}`}>
                missing: <code>{p}</code>
              </li>
            ))}
            {t.added?.map((p) => (
              <li key={`a-${p}`}>
                added: <code>{p}</code>
              </li>
            ))}
          </ul>
        )}
      </section>

      <section className="panel" style={css(stagger(1))}>
        <h2>The kit record against {record.name}</h2>
        <p>
          Read {s.block ? `at block ${s.block}` : "(the chain could not be reached)"}. The record was read on {`2026-11-13`} and is part of the release.{" "}
          <strong className="num">
            {okCount} of {checks.length}
          </strong>{" "}
          checks match.
        </p>
        {groups.map((g) => {
          const ok = g.rows.filter((c) => c.state === "ok").length;
          const tone = g.rows.some((c) => c.state === "mismatch") ? "bad" : g.rows.some((c) => c.state === "unknown") ? "unknown" : "ok";
          return (
            <div className="table-scroll" key={g.id}>
              <table>
                <caption>
                  {g.title}{" "}
                  <span className="chip" data-state={tone}>
                    <span aria-hidden="true">{GLYPH[tone]}</span>
                    <span className="num">
                      {ok} of {g.rows.length}
                    </span>{" "}
                    OK
                  </span>
                </caption>
                <thead>
                  <tr>
                    <th scope="col">Check</th>
                    <th scope="col">Result</th>
                    <th scope="col">Expected, and what was found</th>
                  </tr>
                </thead>
                <tbody>
                  {g.rows.map((c) => (
                    <tr key={c.id}>
                      <td>{c.label}</td>
                      <td>
                        <span className="chip" data-state={TONE[c.state]}>
                          <span aria-hidden="true">{GLYPH[TONE[c.state]]}</span>
                          <strong>{MARK[c.state]}</strong>
                        </span>
                      </td>
                      <td>
                        <code>{c.expected}</code>
                        {c.state !== "ok" && (
                          <>
                            <br />
                            <code>{c.actual}</code>
                          </>
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          );
        })}
        <p>
          Router on the explorer: <a href={`${record.explorer}/address/${record.router.address}`}>{record.router.address}</a>
        </p>
      </section>

      <section className="panel" style={css(stagger(2))}>
        <h2>Review</h2>
        <p className={s.review.status === "revoked" ? "notice bad" : undefined}>
          <strong>{s.review.status.toUpperCase()}</strong> {s.review.detail}
        </p>
        <p className="muted">
          A revocation changes what our list, our hosting and our badge say about a release. It cannot touch the contracts, and it cannot stop anyone running the
          same files from their own disk, where they stay checkable by hash.
        </p>
      </section>
    </div>
  );
}
