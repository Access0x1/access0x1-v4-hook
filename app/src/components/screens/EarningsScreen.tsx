"use client";

import Link from "next/link";
import { useState, type ReactNode } from "react";
import { formatUnits, type Address } from "viem";
import { Fact, Facts } from "@/components/Fact";
import { useEarnings, type Change } from "@/components/useEarnings";
import type { Activity, EarningsSnapshot } from "@/lib/earnings-read";
import { checkpointCall, duration, receivedBy, splitPayout, type Earnings, type Worth } from "@/lib/earnings";
import { amount, blockNo, ratioText, short, utc } from "@/lib/format";
import { addressUrl, blockUrl, ETH_DECIMALS, pools, txUrl, USDC_DECIMALS, type PoolChoice } from "@/lib/kit";

const eth = (v: bigint) => amount(v, ETH_DECIMALS, "ETH");
const usdc = (v: bigint) => amount(v, USDC_DECIMALS, "USDC");
const shares = (v: bigint) => `${v.toLocaleString("en-US")} shares`;
/** token1 is USDC on this kit, counted as one US dollar. */
const usd = (v: bigint) => `${formatUnits(v, USDC_DECIMALS)} USD`;
const worth = (w: Worth | null) =>
  w ? `${eth(w.amount0)} and ${usdc(w.amount1)}, together ${usdc(w.valueIn1)} (${usd(w.valueIn1)})` : "needs a live Chainlink price";

const kindWords: Record<Activity["kind"], string> = {
  swap: "Swap",
  collected: "Fees collected into the pool",
  fee: "Performance fee minted",
  vested: "Shares vested to the curator",
  clawback: "Unvested shares burned (clawback)",
  deposit: "Deposit",
  withdraw: "Withdrawal",
  migratedIn: "Liquidity migrated in",
  migratedOut: "Liquidity migrated out",
  moved: "Range moved",
  released: "Paid out by the split",
};

function detail(a: Activity): string {
  switch (a.kind) {
    case "swap": {
      // The event's amounts are the pool's deltas: positive means the pool received that token.
      const side = (v: bigint | undefined, unit: string, dec: number) => (v === undefined ? "" : `${v >= 0n ? "in" : "out"} ${formatUnits(v < 0n ? -v : v, dec)} ${unit}`);
      return `pool took ${side(a.amount0, "ETH", 18)}, ${side(a.amount1, "USDC", 6)}; fee tier ${(a.feeTier ?? 0) / 10_000}%`;
    }
    case "collected":
      return `${formatUnits(a.amount0 ?? 0n, 18)} ETH, ${formatUnits(a.amount1 ?? 0n, 6)} USDC`;
    case "fee":
      return `${shares(a.shares ?? 0n)} at value/hold ${ratioText(a.ratio ?? 0n)}`;
    case "clawback":
      return `${shares(a.shares ?? 0n)} at value/hold ${ratioText(a.ratio ?? 0n)}`;
    case "vested":
      return `${shares(a.shares ?? 0n)} to ${a.who ? short(a.who) : "the curator"}`;
    case "deposit":
    case "withdraw":
      return `${shares(a.shares ?? 0n)} for ${formatUnits(a.amount0 ?? 0n, 18)} ETH and ${formatUnits(a.amount1 ?? 0n, 6)} USDC, ${a.who ? short(a.who) : ""}`;
    case "migratedIn":
    case "migratedOut":
      return `${shares(a.shares ?? 0n)}, ${a.who ? short(a.who) : ""}`;
    default:
      return "";
  }
}

export function EarningsScreen() {
  const [which, setWhich] = useState<PoolChoice>("routed");
  const { snap, readError, lastChange, reads } = useEarnings(which);
  return <EarningsView which={which} onPick={setWhich} snap={snap} readError={readError} lastChange={lastChange} reads={reads} />;
}

/** The screen's whole page, from a snapshot: no reads here, so a test can render it from fixtures. */
export function EarningsView({
  which,
  onPick,
  snap: raw,
  readError,
  lastChange,
  reads,
}: {
  which: PoolChoice;
  onPick: (k: PoolChoice) => void;
  snap: EarningsSnapshot | null;
  readError: string | null;
  lastChange: Change | null;
  reads: number;
}) {
  const pool = pools[which];
  const snap = raw && raw.id === pool.id ? raw : null;
  const e = snap?.earnings ?? null;
  const at = (what: string) => (snap ? `${what}, block ${blockNo(snap.block)}` : what);
  const cmd = checkpointCall(pool.hook, pool.key);
  const split = snap?.split ?? null;

  return (
    <>
      <h1>Earnings</h1>
      <p className="lede">
        What this pool has earned, what is still on its way to the curator, and what has been paid, read from the chain at one block and
        refreshed on every new block. This screen only reads: it never sends anything.
      </p>

      <div className="row" role="group" aria-label="Pool">
        {(Object.keys(pools) as PoolChoice[]).map((k) => (
          <button key={k} type="button" className="btn quiet" aria-pressed={k === which} onClick={() => onPick(k)}>
            {pools[k].label}
          </button>
        ))}
      </div>
      <p className="small" data-testid="earnings-block">
        {snap ? (
          <>
            Read at block <a href={blockUrl(snap.block)}>{blockNo(snap.block)}</a>
            {e ? `, ${utc(snap.raw?.timestamp ?? 0n)}` : ""}. Read {reads} time{reads === 1 ? "" : "s"} since this screen opened; the last read took{" "}
            {(snap.tookMs / 1000).toFixed(1)} s. Checking for a new block every 3 s (the line at the top says how reads are made).
          </>
        ) : readError ? null : (
          "Reading the pool at the newest block."
        )}
        {lastChange && lastChange.id === pool.id ? (
          <span data-testid="earnings-changed">
            {" "}
            Last change, block {blockNo(lastChange.block)}: {lastChange.names.join(", ")}.
          </span>
        ) : null}
      </p>
      {readError ? (
        <p className="note" role="alert">
          The last read failed: {readError}. {snap ? `The numbers below are from block ${blockNo(snap.block)}.` : "Nothing was read yet."}
        </p>
      ) : null}

      <section className="panel" aria-labelledby="how">
        <h2 id="how">How to read it: earned, accrued, vesting, paid</h2>
        <ul className="small">
          <li>
            <strong>Earned</strong>: swap fees the pool&apos;s range has collected. They belong to everyone who holds shares; the curator takes
            none of them directly.
          </li>
          <li>
            <strong>Accrued</strong>: the curator&apos;s performance fee that the next checkpoint would mint, but has not yet. Nobody has it.
          </li>
          <li>
            <strong>Vesting</strong>: fee shares already minted, held by the hook, released to the curator in a straight line, and burned if the
            gain goes away.
          </li>
          <li>
            <strong>Paid</strong>: shares in the curator&apos;s hands, and, for a curator split, shares sent on to each recipient.
          </li>
        </ul>
        <p className="small">
          These are records of what happened so far. They do not predict what comes next, and nothing here is a yield or a promise.
        </p>
      </section>

      {!snap && !readError ? <p className="small">Reading through the lens, the hook and the PoolManager.</p> : null}

      {snap && !snap.open ? (
        <section className="empty" aria-labelledby="not-open">
          <h2 id="not-open">This pool is not open yet</h2>
          <p>
            Nobody has opened this pool on the {pool.label.toLowerCase()}: lens.rules returns no curator at block {blockNo(snap.block)}. There
            is nothing to earn until the curator calls openPool and someone deposits.
          </p>
        </section>
      ) : null}

      {snap?.open && e?.status === "empty" ? (
        <section className="empty" aria-labelledby="no-liq" data-testid="no-liquidity">
          <h2 id="no-liq">No liquidity yet</h2>
          <p>
            The pool is open but holds no shares, so it earns nothing and no performance fee can accrue. A provider adds ETH and USDC on the{" "}
            <Link href="/money">Deposit screen</Link>; the first swap that crosses the range then earns its fee. Withdrawals are always open.
          </p>
        </section>
      ) : null}

      {snap?.open && e && e.status !== "empty" ? (
        <>
          <PoolSection e={e} at={at} snap={snap.pool.price.live} />
          <FeeSection e={e} at={at} cmd={cmd} feeBps={snap.raw?.feeBps ?? 0} maxAge={snap.pool.bounds.maxAge} />
          <VestingSection e={e} at={at} />
          <CuratorSection snap={snap} e={e} at={at} />
          {split ? (
            <SplitSection
              e={e}
              at={at}
              split={split}
              releases={snap.releases}
              scannedFrom={snap.scannedFrom}
            />
          ) : (
            <section className="empty">
              <h2>No curator split on this pool</h2>
              <p>
                The curator is {snap.curatorIsContract ? "a contract that is not a curator split (a Safe, for example)" : "an account"}: shares that
                vest go to that one address, and nothing is divided on chain. A pool whose curator is a curator split shows each recipient&apos;s
                basis points and payouts here.
              </p>
            </section>
          )}
          <ActivitySection snap={snap} />
        </>
      ) : null}

      <WhySection />
    </>
  );
}

function PoolSection({ e, at, snap }: { e: Earnings; at: (s: string) => string; snap: boolean }) {
  return (
    <>
      <h2>Fees earned by the pool</h2>
      <Facts label="Fees earned by the pool">
        <Fact label="Collected into the pool, ever" src={at("lens.state.fees0 and fees1: swap fees the hook has collected from the range")}>
          {eth(e.collected.amount0)} and {usdc(e.collected.amount1)}
        </Fact>
        <Fact label="Their value when collected" src={at("lens.state.feesValue: token1 value at Chainlink's price at each collection")}>
          {usdc(e.collected.valueIn1)} ({usd(e.collected.valueIn1)})
        </Fact>
        <Fact label="Earned and waiting to be collected" src={at("PoolManager: fee growth inside the range minus the position's last, times its liquidity")}>
          {eth(e.pending.amount0)} and {usdc(e.pending.amount1)}
          {e.pending.valueIn1 !== null ? `, together ${usdc(e.pending.valueIn1)} (${usd(e.pending.valueIn1)})` : ""}
        </Fact>
        <Fact label="Held by everyone in the pool, at Chainlink's price" src={at("range tokens at Chainlink's price plus idle claims, fees waiting not yet included")}>
          {e.holdings ? `${eth(e.holdings.amount0)} and ${usdc(e.holdings.amount1)}, together ${usdc(e.holdings.valueIn1)} (${usd(e.holdings.valueIn1)})` : "needs a live Chainlink price"}
        </Fact>
        <Fact label="Shares in the pool" src={at("hook.totalSupply")}>
          {shares(e.supply)}
        </Fact>
        <Fact label="Chainlink price for this pool" src={at("lens.price")}>
          {snap ? <span className="ok">live</span> : <span className="bad">not live: priced actions wait, withdrawals stay open</span>}
        </Fact>
      </Facts>
    </>
  );
}

function FeeSection({ e, at, cmd, feeBps, maxAge }: { e: Earnings; at: (s: string) => string; cmd: ReturnType<typeof checkpointCall>; feeBps: number; maxAge: number }) {
  const command = `cast send ${cmd.to} "${cmd.signature}" "${cmd.arg}" --rpc-url https://sepolia.unichain.org --account <your keystore account>`;
  return (
    <>
      <h2>Performance fee accrued, not yet crystallised</h2>
      <p>
        The curator earns {feeBps / 100}% of the rise of the pool&apos;s value against holding above its high-water mark, and only when a
        checkpoint runs. This is what a checkpoint run in this block would do. Part of the rise can come from the price moving against the
        holding basket, not only from swap fees, so it is labelled performance above the high-water mark and not swap fees.
      </p>
      <Facts label="Performance fee accrued">
        <Fact label="Value against holding now" src={at("lens.ratio's formula at Chainlink's price; 1 is the same as holding")}>
          {e.ratioNow !== null ? ratioText(e.ratioNow) : "needs a live Chainlink price"}
        </Fact>
        <Fact label="Value against holding, with the fees waiting collected" src={at("what the checkpoint sees: it collects first")}>
          {e.ratioAfter !== null ? ratioText(e.ratioAfter) : "needs a live Chainlink price"}
        </Fact>
        <Fact label="High-water mark" src={at("lens.state.hwm")}>
          {e.hwm > 0n ? ratioText(e.hwm) : "none yet"}
        </Fact>
        <Fact label="Fee a checkpoint would mint" src={at("CuratorMath.feeShares, on the supply after any clawback")}>
          <span data-testid="accrued-fee">{shares(e.accruedFee.shares)}</span>
          {e.accruedFee.shares > 0n ? `, worth ${worth({ shares: e.accruedFee.shares, amount0: e.accruedFee.worth0, amount1: e.accruedFee.worth1, valueIn1: e.accruedFee.valueIn1 })}` : ""}
        </Fact>
      </Facts>
      {e.status === "accruing" ? (
        <p className="note">
          A fee has accrued but nobody holds it yet: it exists only once a checkpoint is sent. Anyone may send one, and it costs the sender gas.
        </p>
      ) : null}
      {e.status === "belowMark" ? (
        <p className="small">
          Nothing has accrued: value against holding with the fees waiting is not above the high-water mark by more than the deadband (0.000001).
        </p>
      ) : null}
      {e.status === "noMark" ? (
        <p className="note">
          The high-water mark is still 0, so the pool has had no checkpoint since its first deposit. The first checkpoint only sets the mark and mints
          nothing: gains before it are never paid. Send one checkpoint straight after the first deposit.
        </p>
      ) : null}
      {e.status === "noPrice" ? (
        <p className="note">
          Chainlink&apos;s price is older than {maxAge} s for this pool, so the accrued fee, the clawback and what is claimable cannot be computed,
          and a checkpoint would revert with NoPrice. Withdrawals do not need the price and stay open.
        </p>
      ) : null}
      <details>
        <summary>How one public checkpoint call crystallises it</summary>
        <p className="small">
          <code>checkpoint(key)</code> is public: it collects the waiting fees, burns what a fallen ratio claws back, releases what is due to the
          curator, and mints a new fee if the ratio is above the mark. It moves no one&apos;s money out. You sign it with your own wallet; this page
          sends nothing.
        </p>
        <pre className="small" style={{ whiteSpace: "pre-wrap", overflowWrap: "anywhere" }} data-testid="checkpoint-command">
          {command}
        </pre>
      </details>
    </>
  );
}

function VestingSection({ e, at }: { e: Earnings; at: (s: string) => string }) {
  const v = e.vesting;
  return (
    <>
      <h2>Fee shares vesting, and the clawback</h2>
      <Facts label="Vesting">
        <Fact label="Vesting now (minted, held by the hook)" src={at("lens.state.unvested")}>
          <span data-testid="unvested">{shares(v.unvested)}</span>
          {v.unvested > 0n ? `, worth ${worth(v.unvestedWorth)}` : ""}
        </Fact>
        <Fact label="Rate" src={at("unvested / (vestUntil - vestFrom), straight line from the last checkpoint")}>
          {v.perSecond !== null && v.perDay !== null
            ? `${v.perSecond.toLocaleString("en-US")} shares per second, ${v.perDay.toLocaleString("en-US")} per day (rounded down)`
            : v.unvested > 0n
              ? "the window is over: everything vests at the next checkpoint"
              : "nothing is vesting"}
        </Fact>
        <Fact label="Time to full vest" src={at("lens.state.vestUntil against this block's time")}>
          {v.unvested > 0n ? (v.secondsToFull > 0n ? `${duration(v.secondsToFull)}, at ${utc(v.vestUntil)}` : "complete") : "nothing is vesting"}
        </Fact>
        <Fact label="Claimable at the next checkpoint" src={at("clawback first, then the part of what is left that is due")}>
          <span data-testid="claimable">{shares(v.claimable)}</span>
          {v.claimable > 0n ? `, worth ${worth(v.claimableWorth)}` : ""}
          <span className="small"> Claimable, not paid: it moves only when a checkpoint is sent.</span>
        </Fact>
        <Fact label="Would be burned at the next checkpoint" src={at("CuratorMath.clawback at the ratio the checkpoint would see")}>
          {shares(v.claw)}
        </Fact>
      </Facts>
      {v.exposure.length > 0 ? (
        <div className="scroll-x">
          <table>
            <caption className="small" style={{ textAlign: "left", paddingBottom: "0.5rem" }}>
              Clawback exposure: how much of the {shares(v.unvested)} still vesting would be burned if value against holding fell to each level.
              Shares the curator already holds are never touched.
            </caption>
            <thead>
              <tr>
                <th scope="col">If value against holding is</th>
                <th scope="col" className="num">Burned</th>
              </tr>
            </thead>
            <tbody>
              {v.exposure.map((x) => (
                <tr key={x.label}>
                  <th scope="row">
                    {ratioText(x.at)} ({x.label === "level" ? "the level at the last fee: nothing burns at or above it" : x.label === "half" ? "halfway down" : "the mark before the last fee: all burns"})
                  </th>
                  <td className="num">{shares(x.claw)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        <p className="small">No fee has been minted yet, so there is nothing a clawback could burn.</p>
      )}
    </>
  );
}

function CuratorSection({ snap, e, at }: { snap: EarningsSnapshot; e: Earnings; at: (s: string) => string }) {
  const r = snap.pool.rules;
  const s = snap.pool.state;
  return (
    <>
      <h2>The curator&apos;s record and what it holds</h2>
      <Facts label="Curator">
        <Fact label="Curator" src={at("lens.rules.curator; fixed when the pool opened")}>
          <a className="addr" href={addressUrl(r.curator)}>{r.curator}</a>{" "}
          {snap.split ? "(a curator split)" : snap.curatorIsContract ? "(a contract)" : "(an account)"}
        </Fact>
        <Fact label="Paid: vested shares the curator holds" src={at("hook.balanceOf(curator, pool id)")}>
          <span data-testid="curator-shares">{shares(e.curatorVested.shares)}</span>
          {e.curatorVested.shares > 0n ? `, worth ${worth(e.curatorVested)} if withdrawn now` : ""}
        </Fact>
        <Fact label="Fee and vesting rules" src={at("lens.rules, fixed for the pool's life")}>
          {r.feeBps / 100}% of the gain above the mark, vesting over {duration(BigInt(r.vestPeriod))}
        </Fact>
        <Fact label="Moves" src={at("lens.state.moves and intentMoves")}>
          {s.moves} in all, {s.intentMoves} by the curator&apos;s signature
        </Fact>
      </Facts>
    </>
  );
}

function SplitSection({ e, at, split, releases, scannedFrom }: { e: Earnings; at: (s: string) => string; split: NonNullable<EarningsSnapshot["split"]>; releases: EarningsSnapshot["releases"]; scannedFrom: bigint }) {
  const next = split.balance + e.vesting.claimable;
  const rows = receivedBy({ recipients: split.recipients, bps: split.bps }, releases, next);
  const total = releases.reduce((t, r) => r.amounts.reduce((a, b) => a + b, t), 0n);
  const approx = (sh: bigint) => (e.holdingsAfter ? worth({ shares: sh, amount0: (e.holdingsAfter.amount0 * sh) / e.supply, amount1: (e.holdingsAfter.amount1 * sh) / e.supply, valueIn1: (e.holdingsAfter.valueIn1 * sh) / e.supply }) : "needs a live Chainlink price");
  return (
    <>
      <h2>The curator split: claimable and paid</h2>
      <Facts label="Curator split">
        <Fact label="Split contract" src={at(`CuratorSplit.split() and version(); the split was set ${split.version.toString()} time(s)`)}>
          <a className="addr" href={addressUrl(split.address)}>{split.address}</a>
        </Fact>
        <Fact label="Vested to the split, not yet paid out" src={at("hook.balanceOf(split, pool id)")}>
          <span data-testid="split-balance">{shares(split.balance)}</span>
        </Fact>
        <Fact label="Claimable in the split at the next checkpoint-and-release" src={at("what is vested to the split plus what the next checkpoint would vest")}>
          {shares(next)}
        </Fact>
        <Fact label="Paid out to recipients, ever" src={`CuratorSplit Released logs from block ${blockNo(scannedFrom)} to this block`}>
          <span data-testid="split-released">{shares(total)}</span>
        </Fact>
      </Facts>
      <div className="scroll-x">
        <table data-testid="split-table">
          <caption className="small" style={{ textAlign: "left", paddingBottom: "0.5rem" }}>
            Each recipient&apos;s fixed share in basis points (10,000 is the whole), the shares it has been paid, and what the next release would
            pay it. A paid share&apos;s worth is today&apos;s, not what it was worth when it was sent. The first recipient also takes the rounding
            remainder.
          </caption>
          <thead>
            <tr>
              <th scope="col">Recipient</th>
              <th scope="col" className="num">Basis points</th>
              <th scope="col" className="num">Paid so far</th>
              <th scope="col" className="num">Worth today</th>
              <th scope="col" className="num">Next release</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.account}>
                <th scope="row">
                  <a className="addr" href={addressUrl(r.account as Address)}>{r.account}</a>
                  {r.bps === null ? <div className="small">no longer in the split</div> : null}
                </th>
                <td className="num">{r.bps === null ? "none now" : r.bps}</td>
                <td className="num">{r.received.toLocaleString("en-US")}</td>
                <td className="num">{approx(r.received)}</td>
                <td className="num">{r.nextRelease.toLocaleString("en-US")}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="small">
        Next release by the contract&apos;s own preview, for the {shares(split.balance)} vested to it now:{" "}
        {split.preview.recipients.map((a, i) => `${short(a)} ${split.preview.amounts[i].toLocaleString("en-US")}`).join(", ")}. Anyone may call{" "}
        <code>release</code> or <code>checkpointAndRelease</code>; the shares can only go to these recipients. The split can be changed by its owner, and each
        change is logged.
      </p>
      {splitPayout(split.balance, split.bps).join() !== split.preview.amounts.map(String).join() ? (
        <p className="note" role="alert">
          This page&apos;s own sum of the next release does not match the contract&apos;s preview. Trust the contract&apos;s numbers and tell the
          maintainers.
        </p>
      ) : null}
    </>
  );
}

function ActivitySection({ snap }: { snap: EarningsSnapshot }) {
  const rows = snap.activity.slice(0, 25);
  return (
    <>
      <h2>Recent activity</h2>
      <p className="small">
        Read from the PoolManager&apos;s Swap logs for this pool and the hook&apos;s and split&apos;s own logs, from block {blockNo(snap.scannedFrom)} to
        block {blockNo(snap.block)}: {snap.swaps} swap{snap.swaps === 1 ? "" : "s"} in that range. The newest 25 are listed.
      </p>
      {rows.length === 0 ? (
        <p className="small">No events in that range yet.</p>
      ) : (
        <div className="scroll-x">
          <table data-testid="activity">
            <thead>
              <tr>
                <th scope="col">Block</th>
                <th scope="col">What</th>
                <th scope="col">Detail</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((a) => (
                <tr key={`${a.tx}-${a.index}`}>
                  <td>
                    <a href={txUrl(a.tx)}>{blockNo(a.block)}</a>
                  </td>
                  <td>{kindWords[a.kind]}</td>
                  <td>{detail(a)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </>
  );
}

function WhySection(): ReactNode {
  return (
    <section className="panel" aria-labelledby="why">
      <h2 id="why">Why a provider would put money in this pool</h2>
      <p className="small">
        Only what the tests hold, with no promise of a yield or of more fees. The hook does not borrow liquidity from other pools by itself: a pool&apos;s depth is
        what its providers deposit, and money from other pools arrives by being moved here (Access0x1Migrate takes a v3-style position in one call).
      </p>
      <ul className="small">
        <li>The range follows Chainlink&apos;s price, so the position is kept around the price instead of drifting out of range (test_rangeFollowsChainlink).</li>
        <li>No stale price or setting can block an exit; withdrawals are paid in kind (test_withoutAPriceSwapsAndExitsGoOnAndNothingIsValued).</li>
        <li>The curator is paid only above its high-water mark, in vesting shares, and an unvested fee is burned if the gain goes away (test_feeOnGainVestsToCurator, test_endToEnd_clawbackBurnsAndNothingIsReleased).</li>
        <li>The record and the pay are on chain, on this page, readable by anyone.</li>
      </ul>
    </section>
  );
}
