"use client";

import { useEffect, useState } from "react";
import type { Address } from "viem";
import { useShell } from "@/components/Shell";
import { readPool, scanOpened, shortError, type Opened, type PoolRead } from "@/lib/chain";
import { blockNo, ratioText, short } from "@/lib/format";
import { addressUrl, deployBlock, kit, switches, txUrl } from "@/lib/kit";

const ONE = 10n ** 18n;

type Row = {
  curator: Address;
  pools: number;
  moves: number;
  intentMoves: number;
  priced: number;
  aboveHold: number;
  ratioSum: bigint;
  opened: Opened[];
};

/**
 * The same sums as Access0x1V4Lens.record (bulletproof 3329e4c): per curator, its pools' move counters, and over
 * the pools holding money with a live Chainlink price, how many are above holding and the sum of their ratios.
 * record itself is not on the deployed lens, so the page adds the per-pool reads up itself.
 */
function tally(opened: Opened[], reads: Map<string, PoolRead>): Row[] {
  const rows = new Map<string, Row>();
  for (const o of opened) {
    const p = reads.get(`${o.hook}-${o.id}`);
    if (!p || p.rules.curator.toLowerCase() !== o.curator.toLowerCase()) continue;
    const key = o.curator.toLowerCase();
    const r = rows.get(key) ?? { curator: o.curator, pools: 0, moves: 0, intentMoves: 0, priced: 0, aboveHold: 0, ratioSum: 0n, opened: [] };
    r.pools++;
    r.moves += p.state.moves;
    r.intentMoves += p.state.intentMoves;
    r.opened.push(o);
    if (p.price.live && p.ratio !== null) {
      r.priced++;
      r.ratioSum += p.ratio;
      if (p.ratio > ONE) r.aboveHold++;
    }
    rows.set(key, r);
  }
  return [...rows.values()].sort((a, b) => {
    const av = a.priced ? a.ratioSum / BigInt(a.priced) : 0n;
    const bv = b.priced ? b.ratioSum / BigInt(b.priced) : 0n;
    if (av !== bv) return av > bv ? -1 : 1;
    return b.moves - a.moves;
  });
}

export function CuratorsScreen() {
  const { facts } = useShell();
  const [rows, setRows] = useState<Row[] | null>(null);
  const [opened, setOpened] = useState<Opened[]>([]);
  const [error, setError] = useState<string | null>(null);
  const block = facts?.block;

  useEffect(() => {
    if (block === undefined) return;
    let live = true;
    (async () => {
      const o = await scanOpened(block);
      const reads = new Map<string, PoolRead>();
      await Promise.all(o.map(async (x) => reads.set(`${x.hook}-${x.id}`, await readPool(x.hook, x.id, block))));
      if (!live) return;
      setOpened(o);
      setRows(tally(o, reads));
      setError(null);
    })().catch((e) => live && setError(shortError(e)));
    return () => {
      live = false;
    };
  }, [block]);

  return (
    <>
      <h1>Curators, judged by their own pools</h1>
      <p className="lede">
        Every curator who opened a pool on either hook, with the record the hook keeps for each pool on every move. Nobody
        can edit these numbers: they are the pools&apos; own counters and Chainlink-priced ratios.
      </p>
      <p className="small">
        Source: the PoolOpened logs of the routed hook from block {blockNo(deployBlock.hook)} and the CoW hook from block{" "}
        {blockNo(deployBlock.cowHook)}
        {block !== undefined ? ` to block ${blockNo(block)}` : ""}, then lens.rules, lens.state, lens.price and lens.ratio for
        each pool at that block. Added up here exactly as lens.record adds them; record is not on the deployed lens.
      </p>
      {switches.graphUrl ? (
        <p className="note">
          NEXT_PUBLIC_GRAPH_URL is set, but this build does not query a subgraph yet: the list below is read from the chain.
        </p>
      ) : null}

      {error ? (
        <p className="note" role="alert">
          The logs could not be read: {error}. Use &quot;Read the chain again&quot; at the top.
        </p>
      ) : null}
      {!rows && !error ? <p className="small">Reading the logs, 1,000 blocks per request.</p> : null}

      {rows && rows.length === 0 ? (
        <section className="empty">
          <h2>No curator yet</h2>
          <p>
            No pool has been opened on the routed hook (<a className="addr" href={addressUrl(kit.hook)}>{short(kit.hook)}</a>) or the
            CoW hook (<a className="addr" href={addressUrl(kit.cowHook)}>{short(kit.cowHook)}</a>) up to block{" "}
            {block !== undefined ? blockNo(block) : "…"}. A curator appears here as soon as its openPool transaction lands.
          </p>
        </section>
      ) : null}

      {rows && rows.length > 0 ? (
        <div className="scroll-x">
          <table>
            <caption className="small" style={{ textAlign: "left", paddingBottom: "0.5rem" }}>
              Sorted by the average value against holding over the curator&apos;s priced pools, then by moves. Read at block{" "}
              {block !== undefined ? blockNo(block) : ""}.
            </caption>
            <thead>
              <tr>
                <th scope="col">Curator</th>
                <th scope="col" className="num">Pools</th>
                <th scope="col" className="num">Moves</th>
                <th scope="col" className="num">Signed moves</th>
                <th scope="col" className="num">Priced pools</th>
                <th scope="col" className="num">Above holding</th>
                <th scope="col" className="num">Average value / hold</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.curator}>
                  <th scope="row">
                    <a className="addr" href={addressUrl(r.curator)}>{r.curator}</a>
                    <div className="small">
                      Opened:{" "}
                      {r.opened.map((o, i) => (
                        <span key={o.tx}>
                          {i > 0 ? ", " : ""}
                          <a href={txUrl(o.tx)}>block {blockNo(o.block)}</a>
                        </span>
                      ))}
                    </div>
                  </th>
                  <td className="num">{r.pools}</td>
                  <td className="num">{r.moves}</td>
                  <td className="num">{r.intentMoves}</td>
                  <td className="num">{r.priced}</td>
                  <td className="num">{r.aboveHold}</td>
                  <td className="num">{r.priced ? ratioText(r.ratioSum / BigInt(r.priced)) : "no priced pool"}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="small">
            {opened.length} PoolOpened logs found. A priced pool holds money and has a live Chainlink price now; 1 means the
            same as holding.
          </p>
        </div>
      ) : null}
    </>
  );
}
