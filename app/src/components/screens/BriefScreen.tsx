import type { Route } from "next";
import Link from "next/link";
import { asks, beyond, crops, fixed, limits, usedFor } from "@/lib/brief";

/** Judge-facing: what Uniswap asked for, in the host's words, and what this hook answers. Static: it reads no chain. */
export function BriefScreen() {
  const built = asks.filter((a) => a.status === "built").length;
  return (
    <>
      <h1>What Uniswap asked for, and what this hook answers</h1>
      <p className="lede">
        The asks below are in the host&apos;s own words from the UHI11 theme workshop. Each answer names the test that holds it. {built} of {asks.length} are built;
        the rest say so.
      </p>

      {asks.map((a) => (
        <section key={a.quote} className="panel" aria-label={a.quote}>
          <blockquote style={{ margin: 0 }}>&ldquo;{a.quote}&rdquo;</blockquote>
          <p>{a.answer}</p>
          <p className="small">
            <span className={a.status === "built" ? "ok" : "bad"}>{a.status === "built" ? "Built" : "Not built"}</span>
            {a.proof ? (
              <>
                {" "}
                &middot; held by <code>{a.proof}</code>
              </>
            ) : null}
            {a.screen ? (
              <>
                {" "}
                &middot; see it on <Link href={a.screen.href as Route}>{a.screen.label}</Link>
              </>
            ) : null}
          </p>
        </section>
      ))}

      <h2>This hook is CROPS</h2>
      <p className="small">
        The Ethereum Foundation asks for software that is censorship resistant, open source, private and secure (CROPS). Each line below is in this repo,
        with the test or file that holds it. This is not an entry in an Ethereum Foundation prize.
      </p>
      <div className="row" style={{ alignItems: "stretch", flexWrap: "wrap" }}>
        {crops.map((c) => (
          <section key={c.letter} className="panel" style={{ flex: "1 1 16rem" }}>
            <h3>
              {c.letter}: {c.word}
            </h3>
            <p>{c.body}</p>
            <p className="small">
              Held by <code>{c.proof}</code>
            </p>
          </section>
        ))}
      </div>

      <h2>What earlier designs lacked, and what this hook does instead</h2>
      <div className="scroll-x">
        <table>
          <thead>
            <tr>
              <th scope="col">What was lacking</th>
              <th scope="col">What this hook does</th>
              <th scope="col">Status</th>
              <th scope="col">Held by</th>
            </tr>
          </thead>
          <tbody>
            {fixed.map((f) => (
              <tr key={f.lacked}>
                <th scope="row">{f.lacked}</th>
                <td>{f.does}</td>
                <td className={f.status === "built" ? "ok" : "bad"}>{f.status === "built" ? "Built" : "Not built"}</td>
                <td>{f.proof ? <code>{f.proof}</code> : null}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <h2>What each part is for</h2>
      <p className="small">One column for a provider who puts money in, one for a developer who adds an app to a pool. The routing parts are for the developer.</p>
      <div className="scroll-x">
        <table>
          <thead>
            <tr>
              <th scope="col">Part</th>
              <th scope="col">If you provide liquidity</th>
              <th scope="col">If you build an app</th>
              <th scope="col">Held by</th>
            </tr>
          </thead>
          <tbody>
            {usedFor.map((u) => (
              <tr key={u.part}>
                <th scope="row">{u.part}</th>
                <td>{u.forLp}</td>
                <td>{u.forDev}</td>
                <td>
                  <code>{u.proof}</code>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <h2>Beyond the brief</h2>
      <p className="small">
        Built from the Ethereum Foundation&apos;s Mumbai prizes for censorship resistance and privacy. This is not an entry in an Ethereum Foundation prize.
      </p>
      {beyond.map((b) => (
        <section key={b.title} className="panel">
          <h3>{b.title}</h3>
          <p>{b.body}</p>
          <p className="small">
            Held by <code>{b.proof}</code>
          </p>
        </section>
      ))}

      <h2>What this does not hide, and what is not done</h2>
      <ul>
        {limits.map((l) => (
          <li key={l}>{l}</li>
        ))}
      </ul>
    </>
  );
}
