"use client";

// THE FRONT PAGE: a Uniswap v4 pool first (owner, 2026-11-21), four live numbers read from the chain, one thing to do, what Mandate adds to a
// v4 pool (each line tied to the callback or verb that does it), that it is still Uniswap, how it works in three steps, what it does not
// protect against, and a way to send it to someone. Plain words first; the Pool page carries the detail and the sources.

import { useState } from "react";
import type { Address } from "viem";
import { SampleTag } from "../../components/kit/sample-tag";
import { Stat, StatGrid } from "../../components/kit/stat";
import { FirstActions, PageFrame, ReadState } from "../components/frame";
import { StepTracker, freeCoinLinks } from "../components/step-tracker";
import { AskPanel } from "../components/ask-panel";
import { OfferCard } from "../components/offer-card";
import { PUBLIC_URL, at } from "../components/site";
import { NET, NETWORK, isTestChain, lend, mandate, networkOfChain, type MandateRecord } from "../deployment";
import { withNet, type NetKey } from "../net";
import { NetA, useLoadNet } from "../components/net-link";
import { LIVE_ON, MAINNETS, PROOF, listed, n } from "../proof";
import { pipsToPercent } from "../fee";
import type { Settings } from "../lens";
import { priceAtTick } from "../math";
import { priceAge, priceGap, ticksAsPercent, type PoolView } from "../pool-view";
import { restorePlan } from "../restore";
import { FLAGS, HOOK_MASK, addressBits, hex4, type FlagName } from "../record";
import { usePool } from "../use-pool";
import { useAccount } from "../use-account";
import { useJourney } from "../use-journey";
import { LiveLine } from "../components/live-line";
import { feeOf } from "./pool";

/** The callbacks Uniswap v4 calls on this hook: the low 14 bits of its address (v4 calls a hook for nothing else), or the design's mask while the record has no address. */
export function uniswapCalls(hook: Address | null): { bits: string; names: FlagName[]; fromAddress: boolean } {
  const bits = hook ? addressBits(hook) : HOOK_MASK;
  return { bits: hex4(bits), names: FLAGS.filter(([, bit]) => (bits & bit) !== 0).map(([name]) => name), fromAddress: hook !== null };
}

export type Add = { title: string; here: string; plain: string; by: { kind: "callback"; name: FlagName } | { kind: "verb"; name: string } };

/**
 * What it adds to a Uniswap v4 pool, each line with what a plain v4 pool does instead and the callback or verb that does it (README,
 * "What happens inside each hook function"). `s` is the pool's settings when they were read: its own numbers then, the rule's words before.
 */
export function uniswapAdds(s: Settings | null): Add[] {
  const near = s ? `${s.offsetMax} ticks` : "the number of ticks the pool fixed when it opened (offsetMax)";
  const cap = s ? `${s.feeCapBps / 100}%` : "a part fixed when the pool opened (at most 20%)";
  const vest = s ? `${Number((s.vestPeriod / 86_400).toFixed(2))} days` : "days";
  return [
    {
      title: "The range follows the price.",
      here: "When the price has left the range, the first swap of a block puts the range back at the price with everything the pool holds, at the same width. With the fee curve on, a pool that floats counts as two coins, and its range then moves only on a block's first swap whose limit lies past Chainlink's price, or by the curator's signed width: arbitrage alone does not move it.",
      plain: "A plain v4 position stays where it was placed and earns nothing once the price leaves it, until its owner sends a transaction to move it.",
      by: { kind: "callback", name: "beforeSwap" },
    },
    {
      title: "The fee follows the market.",
      here: "In a changing-fee pool each swap pays min(cap, base + gap × gapSlope + move × moveSlope), the cap at most 1%: more while the pool is away from Chainlink's price or Chainlink has just moved. It is set through v4's fee override.",
      plain: "A plain v4 pool charges every swap the one fee it was created with.",
      by: { kind: "callback", name: "beforeSwap" },
    },
    {
      title: "Swaps meet waiting swaps first.",
      here: "An exact-input swap is first filled from coins waiting to swap the other way, at Chainlink's price, for half the fee, which goes to the pool's members. Only the rest runs through the pool.",
      plain: "In a plain v4 pool every swap runs through the pool's liquidity.",
      by: { kind: "callback", name: "beforeSwapReturnDelta" },
    },
    {
      title: "Limit orders fill inside the pool.",
      here: "An order one tick-spacing wide, placed on the far side of the price, is filled when a swap carries the price across it (at most 32 tick-spacings per swap).",
      plain: "A plain v4 pool has no orders: a position the price crossed stays open until its owner closes it.",
      by: { kind: "callback", name: "afterSwap" },
    },
    {
      title: "It opens at Chainlink's price.",
      here: "A pool on this hook starts only through open, which reads Chainlink and starts the pool at its price. Every other start is refused.",
      plain: "Anyone may start a plain v4 pool at any price they choose.",
      by: { kind: "callback", name: "beforeInitialize" },
    },
    {
      title: "Outside money follows the pool's rules.",
      here: "An open pool takes liquidity from outside as any v4 pool does. A gated or close-only pool refuses it, so money enters only through join, where the gate is asked.",
      plain: "Anyone may add liquidity to a plain v4 pool.",
      by: { kind: "callback", name: "beforeAddLiquidity" },
    },
    {
      title: "No one joins at a pushed price.",
      here: `Money goes in only while Chainlink's price is fresh and the pool is within ${near} of it, so no one puts money in at a price someone pushed.`,
      plain: "A plain v4 pool takes liquidity at whatever price it shows.",
      by: { kind: "verb", name: "join" },
    },
    {
      title: "One range, shares for everyone.",
      here: "Everyone holds shares of the same range, its collected fees included, and shares move like a token (transfer, approve).",
      plain: "In a plain v4 pool each provider places and looks after a position of their own.",
      by: { kind: "verb", name: "transfer" },
    },
    {
      title: "Leaving never waits.",
      here: "Exit needs only your shares: no price, no permission and no one else. The hook's address has no remove-liquidity bit, and the hook has no owner, no pause and no upgrade.",
      plain: "In a plain v4 pool the owner removes a position, and a hook with a remove-liquidity callback can refuse it.",
      by: { kind: "verb", name: "exit" },
    },
    {
      title: "A curator, inside fixed limits.",
      here: `A curator sets only the range's width, inside bounds fixed when the pool opened; the hook places it. The curator is paid at most ${cap} of the gain above the pool's best mark, in shares, released over ${vest}. What is not yet released is burned if the value of a share falls.`,
      plain: "A plain v4 pool has no curator: each provider moves their own position.",
      by: { kind: "verb", name: "steer" },
    },
  ];
}

/** What Mandate adds, and that it is still Uniswap: drawn before anything is read, with the pool's own numbers once it is. */
export function UniswapPanels({ settings, hook }: { settings: Settings | null; hook: Address | null }) {
  const calls = uniswapCalls(hook);
  const adds = uniswapAdds(settings);
  return (
    <>
      <details className="panel">
        <summary>
          <h2>What it adds to a Uniswap v4 pool</h2>
        </summary>
        <div className="stack">
          <p className="muted">{adds.length} things a plain v4 pool does not do. Open one to see how, and what a plain pool does instead.</p>
          {/* one line each on a phone, the detail behind it (a wall of ten paragraphs ran about 6,000 px at 360 px wide, duo-check 2026-11-21) */}
          {adds.map((a) => (
            <details key={a.title}>
              <summary>{a.title}</summary>
              <p>{a.here}</p>
              <p className="muted">{a.plain}</p>
              <p className="muted">
                Done by <code>{a.by.name}</code>, {a.by.kind === "callback" ? "which Uniswap v4 calls on the hook" : "which anyone calls on the hook"}.
              </p>
            </details>
          ))}
        </div>
      </details>

      <details className="panel">
        <summary>
          <h2>Still Uniswap</h2>
        </summary>
        <p>
          Every swap goes through Uniswap v4&apos;s PoolManager, from any router, like any v4 swap. The coins sit in the PoolManager as the hook&apos;s
          positions and claims; the hook keeps the record of whose shares are whose.
        </p>
        <p>
          Uniswap calls a hook only for the bits its address carries.{" "}
          {calls.fromAddress ? "This hook's address ends in" : "No hook address is in the record yet; the design fixes"} <code>{calls.bits}</code>:{" "}
          {calls.names.join(", ")}, and nothing else.
        </p>
      </details>
    </>
  );
}

/** The four numbers a newcomer asks about, each from a reading (the fee is computed from readings, as on the Pool page). With the record's
 *  swap router, a pool away from Chainlink's price is still open: a join puts the price back first (extend/restore.ts). */
export function headline(view: PoolView, router: Address | null = null) {
  const age = priceAge(view);
  const fee = feeOf(view, age.live);
  // a pool that charges the gap to one side only: the two directions pay different fees right now, so both are shown
  const low = Math.min(feeOf(view, age.live, true).fee, feeOf(view, age.live, false).fee);
  const t0 = view.token0.value;
  const t1 = view.token1.value;
  return {
    pair: `${t0.symbol}/${t1.symbol}`,
    price: view.refTick === null ? null : priceAtTick(view.refTick, t0.decimals, t1.decimals).toPrecision(6),
    unit: `${t1.symbol} per ${t0.symbol}`,
    fee: low === fee.fee ? pipsToPercent(fee.fee) : `${pipsToPercent(low)} to ${pipsToPercent(fee.fee)}`,
    feeNote:
      low === fee.fee
        ? "goes to the pool's members"
        : `the higher fee for a swap that moves the price ${view.settings.value.flow === 1 ? "further from" : "back toward"} Chainlink's; goes to the pool's members`,
    live: age.live,
    // the hook's two rules before it takes new money (Price.sol `read`, Money.sol `_near`), the same ones the money page applies
    join: (() => {
      if (!age.live) return { open: false, hint: "Chainlink's price is too old; leaving never waits" };
      const g = priceGap(view);
      const r = restorePlan(view, router);
      if (r.kind === "swap") return { open: true, hint: `the pool is ${ticksAsPercent(r.swap.gap)}% from Chainlink's price; a join puts it back first` };
      if (g.near) return { open: true, hint: "the price is live and the pool is at it" };
      return {
        open: false,
        hint: g.gap === null ? "no price from Chainlink; leaving never waits" : `the pool is ${ticksAsPercent(g.gap)}% from Chainlink's price; leaving never waits`,
      };
    })(),
    inRange: view.slot0.value.tick >= view.book.value.lower && view.slot0.value.tick < view.book.value.upper,
    block: view.slot0.block,
  };
}

/** What goes out when someone shares the page: the live fee when there is a reading, nothing invented when there is not. */
export function shareText(view: PoolView | null): string {
  const base = "Access0x1 Hook: a Uniswap v4 pool whose range follows Chainlink's price, and you can take your money out any time.";
  if (!view || view.sample) return base;
  const h = headline(view);
  return `${base} A swap in the ${h.pair} pool pays ${h.fee} right now.`;
}

/** The card people send: the live fee when there is a reading, and nothing invented when there is not. Its link names the network it was
 *  made on (`net`, net.ts withNet): a card that says Real money on Base opens on Base, a test card on test coins. */
export function offerOf(view: PoolView | null, chainName: string, test: boolean = isTestChain(NETWORK.chainId), net: NetKey = NET) {
  const h = view && !view.sample ? headline(view) : null;
  return {
    pair: view ? `${view.token0.value.symbol}/${view.token1.value.symbol}` : "",
    fee: h ? h.fee : null,
    chainName,
    test,
    // no view is a deployed pool still being read (a record with nothing deployed always has the sample's view): never tagged Sample
    sample: view?.sample ?? false,
    link: withNet(PUBLIC_URL, net),
    text: shareText(view),
  };
}

export function HomeBody({ view, router = null }: { view: PoolView; router?: Address | null }) {
  const h = headline(view, router);
  const where = view.sample ? "sample" : `read at block ${h.block.toString()}`;
  return (
    <>
      <div className="panel stack">
        <h2>The {h.pair} pool right now</h2>
        {view.sample && <SampleTag />}
        <div className="home-stats">
          <StatGrid label={`The ${h.pair} pool right now`}>
            <Stat label="Chainlink's price" value={h.price ?? "no price"} state={h.price ? "ok" : "bad"} hint={h.unit} source={where} />
            <Stat label="A swap pays" value={h.fee} hint={h.feeNote} source={where} />
            <Stat label="Joining is" value={h.join.open ? "Open" : "Paused"} state={h.join.open ? "ok" : "bad"} hint={h.join.hint} />
            <Stat label="The pool's money is" value={h.inRange ? "Working" : "Waiting"} state={h.inRange ? "ok" : "unknown"} hint={h.inRange ? "in range, earning fees" : "out of range until the next move"} />
          </StatGrid>
        </div>
        <p>
          <NetA href={at("/pool/")}>See the pool in detail</NetA>
        </p>
        <p className="muted">
          {/* twenty-second review: "marked Sample" only where the sample is shown */}
          {view.sample
            ? "Every number here is read from the chain or worked out from what was read, and marked Sample when it is not."
            : "Every number here is read from the chain or worked out from what was read."}
        </p>
      </div>
    </>
  );
}

function HowAndLimits() {
  return (
    <>
      <details className="panel">
        <summary>
          <h2>How it works</h2>
        </summary>
        <ol className="steps-plain">
          <li>
            <div>
              <strong>You put in two coins.</strong> Connect your wallet, choose how much, and you get shares of the pool.
            </div>
          </li>
          <li>
            <div>
              <strong>Uniswap swaps run through them.</strong> The range follows Chainlink&apos;s price, so your coins stay where swaps happen. Every swap pays a fee,
              and your shares hold your part of it.
            </div>
          </li>
          <li>
            <div>
              <strong>You take them out whenever you like.</strong> The exit needs no price, no permission and no one else. It works even from a saved copy of the page.
            </div>
          </li>
        </ol>
      </details>

      <details className="panel">
        <summary>
          <h2>What it does not do</h2>
        </summary>
        <ul className="plain-list">
          <li>It does not hold the coins&apos; prices still. What you take out is worth what the two coins are worth then.</li>
          <li>It does not let a curator take your coins. A curator moves the range, never the coins, and only inside fixed limits.</li>
          <li>
            It does not need you to trust this page. The contracts are public; the <NetA href={at("/curators/")}>curators page</NetA> shows each pool's curator, its fixed limits and its last move.
          </li>
        </ul>
      </details>
    </>
  );
}

/** Where the hook runs today, where it goes next, and how it is checked: the numbers from extend/proof.ts (held equal to docs/PROOF.md by a
 *  test), the networks from the deploy scripts, and no address on a main network until a live deploy was read back into the record. */
export function WhereAndProof({ rec }: { rec: MandateRecord }) {
  const short = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`;
  const live = MAINNETS.filter((m) => m.status === "live" && m.hook);
  const oneAddress = live.length > 0 && live.every((m) => (m.hook as string).toLowerCase() === (live[0].hook as string).toLowerCase());
  return (
    <details className="panel">
      <summary>
        <h2>Where it is live, and how it is checked</h2>
      </summary>
      <div className="stack">
      {live.length > 0 && (
        <p>
          <strong>{LIVE_ON}</strong>
          {oneAddress ? (
            <>
              , at one address, <code>{live[0].hook}</code>:{" "}
            </>
          ) : (
            ": "
          )}
          {live.map((m, i) => (
            <span key={m.chainId}>
              {i > 0 && (i === live.length - 1 ? " and " : ", ")}
              <a href={`${m.explorer}/address/${m.hook}#code`}>{oneAddress ? m.name : `${m.name} (${short(m.hook as string)})`}</a>
            </span>
          ))}
          , read back from the chain after its deploy.
        </p>
      )}
      <p>
        <strong>These pages:</strong>{" "}
        {isTestChain(rec.chainId) ? `their buttons use a test pool on ${rec.chainName}, with test coins of no value.` : `their buttons use the hook's pool on ${rec.chainName}, with real money.`}{" "}
        {rec.hook ? (
          <>
            Its hook&apos;s source is on the explorer:{" "}
            <a href={`${(networkOfChain(rec.chainId) ?? NETWORK).explorer}/address/${rec.hook}#code`}>
              <code>{short(rec.hook)}</code>
            </a>
            .
          </>
        ) : (
          "No hook address is in this copy's record yet."
        )}
      </p>
      <ul className="plain-list">
        <li>
          {n(PROOF.tests)} tests pass (<code>forge test</code>, hook commit <code>{PROOF.commit}</code>).
        </li>
        <li>
          Tests run {n(PROOF.lines.hit)} of the {n(PROOF.lines.of)} lines of the hook&apos;s source
          {/* said only while it is true: with exactly one line unrun, it is the refusal no call can reach (docs/PROOF.md names every unrun line) */}
          {PROOF.lines.of - PROOF.lines.hit === 1 ? "; the one left is a refusal that cannot be reached" : ""}. Branches{" "}
          {n(PROOF.branches.hit)} of {n(PROOF.branches.of)}, functions {n(PROOF.functions.hit)} of {n(PROOF.functions.of)}.
        </li>
        <li>
          Every guard is broken on purpose, one at a time, and must make a test fail ({n(PROOF.mutations)} breaks,{" "}
          <code>script/sabotage.sh</code>; <code>docs/PROOF.md</code> says which runs hold each, and which did not).
        </li>
        {PROOF.forks.map((f) => (
          <li key={f.what}>
            On a copy of the real network: {f.what}, {f.passed} of {f.of} tests passed{f.block ? ` at block ${n(f.block)}` : ""} ({f.on}).
          </li>
        ))}
      </ul>
      </div>
    </details>
  );
}

/** What a person does here, in order, each step a link to its page (owner, 2026-12-05: "get those pages in order and organized"). The
 *  lend page is listed only while a lend record names it (components/site.ts navOf's rule). */
export function UseIt() {
  const steps = [
    { href: at("/pool/"), title: "Read the pool", words: "" },
    { href: at("/money/"), title: "Put money in", words: "earn swap fees" },
    ...(lend.length > 0 ? [{ href: at("/lend/"), title: "Lend or bring a stock", words: "test networks" }] : []),
    { href: at("/exit/"), title: "Take it out", words: "any time" },
  ];
  return (
    <div className="panel stack">
      <h2>In order</h2>
      <ol className="steps-plain">
        {steps.map((s) => (
          <li key={s.href}>
            <div>
              <strong>
                <NetA href={s.href}>{s.title}</NetA>
              </strong>
              {s.words && <span className="muted">: {s.words}</span>}
            </div>
          </li>
        ))}
      </ol>
    </div>
  );
}

export function HomePage({ rec = mandate }: { rec?: MandateRecord }) {
  const [index] = useState(0);
  const { view, status, problem, readAt, live: readsAgain, refresh } = usePool(rec, index);
  const { account, connect } = useAccount(rec);
  const read = view && !view.sample ? view : null;
  const path = useJourney(rec.hook, account, read ? [read.key.currency0, read.key.currency1] : null, read ? read.poolId : null);
  const net = useLoadNet() ?? "test";
  return (
    <PageFrame
      hero
      kicker="A Uniswap v4 hook · priced by Chainlink"
      title="A Uniswap pool that keeps your coins where the swaps are."
      lead="Swaps pay a fee that follows the market. Providers hold shares, collect every swap's fee, and leave any time."
      reads={{ chain: rec.chainName, now: status === "reading" }}
      actions={<FirstActions primary={{ href: at("/money/"), label: "Put money in" }} />}
    >
      <StepTracker reads={path} connect={connect} primaryDoes={[3]} coinLinks={read ? freeCoinLinks(read, rec) : []} />
      <ReadState status={status} chainName={rec.chainName} problem={problem} retry={readsAgain ? refresh : undefined}>
        <LiveLine view={view} readAt={readAt} />
      </ReadState>
      {view && <HomeBody view={view} router={rec.swapRouter} />}
      <UseIt />
      <UniswapPanels settings={view && !view.sample ? view.settings.value : null} hook={rec.hook} />
      <HowAndLimits />
      <WhereAndProof rec={rec} />
      <details className="panel">
        <summary>
          <h2>Send it to someone</h2>
        </summary>
        <OfferCard offer={offerOf(view, rec.chainName, isTestChain(rec.chainId), net)} />
      </details>
      <details className="panel">
        <summary>
          <h2>Ask a question</h2>
        </summary>
        <AskPanel />
      </details>
    </PageFrame>
  );
}
