"use client";

import Link from "next/link";
import { Fact, Facts } from "@/components/Fact";
import { RangeChart } from "@/components/RangeChart";
import { useLivePool } from "@/components/usePool";
import { age, amount, blockNo, ratioText, utc } from "@/lib/format";
import { addressUrl, ETH_DECIMALS, kit, liveId, liveKey, USDC_DECIMALS } from "@/lib/kit";
import { reach, usdPerEth } from "@/lib/ticks";

export function PoolScreen() {
  const { pool, history, error, facts } = useLivePool(true);
  const at = (what: string) => (pool ? `${what}, block ${blockNo(pool.block)}` : what);

  const centre = pool?.open && pool.price.live ? pool.price.tick : (facts?.tick ?? null);
  const r = pool?.open ? reach(liveKey.tickSpacing, pool.bounds.wMax, pool.bounds.oMax) : null;

  return (
    <>
      <h1>ETH and USDC, kept in range by Chainlink&apos;s price</h1>
      <p className="lede">
        One Uniswap v4 pool on Unichain Sepolia. Everyone&apos;s money sits in one range that the hook moves to follow
        Chainlink, inside bounds fixed when the pool opened. Fee tier 0.05% (500), tick spacing 10.
      </p>

      {error ? (
        <p className="note" role="alert">
          The lens did not answer: {error}. Use &quot;Read the chain again&quot; at the top.
        </p>
      ) : null}

      <RangeChart
        centre={centre}
        range={pool?.open ? [pool.state.lower, pool.state.upper] : null}
        reach={r}
        lastCentre={pool?.open ? pool.lastCentreTick : null}
        history={history}
        block={pool?.block ?? facts?.block ?? null}
      />

      {!pool && !error ? <p className="small">Reading the pool through the lens.</p> : null}

      {pool && !pool.open ? (
        <section className="empty" aria-labelledby="not-open">
          <h2 id="not-open">The pool is not open yet</h2>
          <p>
            Nobody has opened this pool on the hook: lens.rules returns no curator at block {blockNo(pool.block)}. Until the
            curator calls openPool there is no range, no bounds and no money in it, and nothing on this screen can change.
            The Curators screen lists every pool that has opened on either hook.
          </p>
          <p>What the chain already says:</p>
        </section>
      ) : null}

      <Facts label="Price">
        <Fact label="Chainlink, ETH in USDC" src={facts ? `price source referencePrice(ETH, USDC), block ${blockNo(facts.block)}` : "reading"}>
          {facts && facts.sqrtP > 0n ? `${usdPerEth(facts.sqrtP)} USDC per ETH, tick ${facts.tick}` : facts ? "no answer (0)" : "…"}
        </Fact>
        <Fact label="Chainlink updated" src="the feed's updatedAt, as the price source reports it">
          {facts && facts.updatedAt > 0n ? `${utc(facts.updatedAt)} (${age(facts.updatedAt)})` : "…"}
        </Fact>
        {pool?.open ? (
          <Fact label="Live for this pool" src={at(`lens.price; older than ${pool.bounds.maxAge} s counts as no price`)}>
            {pool.price.live ? <span className="ok">Yes, tick {pool.price.tick}</span> : <span className="bad">No: priced actions wait, withdrawals stay open</span>}
          </Fact>
        ) : null}
      </Facts>

      {pool?.open ? (
        <>
          <h2>Value against holding</h2>
          <p>
            The ratio compares what the pool&apos;s money is worth now with what the same deposits would be worth if they had
            simply been held, both at Chainlink&apos;s price. 1 means exactly the same. The curator&apos;s fee is paid only on
            rises above the high-water mark.
          </p>
          <Facts label="Value against holding">
            <Fact label="Value / hold" src={at("lens.ratio")}>
              {pool.ratio !== null ? ratioText(pool.ratio) : `not available (${pool.ratioError})`}
            </Fact>
            <Fact label="High-water mark" src={at("lens.state.hwm")}>
              {pool.state.hwm > 0n ? ratioText(pool.state.hwm) : "none yet"}
            </Fact>
            <Fact label="Value now" src={at("lens.valueAndCap, in token1")}>
              {pool.valueAndCap ? amount(pool.valueAndCap[0], USDC_DECIMALS, "USDC") : "needs a live price"}
            </Fact>
            <Fact label="Capacity now" src={at("lens.valueAndCap")}>
              {pool.valueAndCap ? amount(pool.valueAndCap[1], USDC_DECIMALS, "USDC") : "needs a live price"}
            </Fact>
            <Fact label="ETH held" src={at("lens.holdings, at the pool's price, fees not yet collected")}>
              {amount(pool.holdings[0], ETH_DECIMALS, "ETH")}
            </Fact>
            <Fact label="USDC held" src={at("lens.holdings")}>
              {amount(pool.holdings[1], USDC_DECIMALS, "USDC")}
            </Fact>
          </Facts>

          <h2>The range and its rules</h2>
          <Facts label="Range and rules">
            <Fact label="Managed range" src={at("lens.state")}>
              ticks {pool.state.lower} to {pool.state.upper}
            </Fact>
            <Fact label="Liquidity in it" src={at("lens.liquidity")}>
              {pool.liquidity.toString()} (v4 liquidity units)
            </Fact>
            <Fact label="Moves" src={at("lens.state.moves and intentMoves")}>
              {pool.state.moves} in all, {pool.state.intentMoves} by the curator&apos;s signature
            </Fact>
            <Fact label="Last move" src={at("lens.state.lastMoved")}>
              {pool.state.lastMoved > 0n ? `block ${blockNo(pool.state.lastMoved)}` : "never"}
            </Fact>
            <Fact label="Half-width allowed" src={at("lens.bounds.wMin and wMax")}>
              {pool.bounds.wMin} to {pool.bounds.wMax} ticks
            </Fact>
            <Fact label="Offset from Chainlink allowed" src={at("lens.bounds.oMax")}>
              up to {pool.bounds.oMax} ticks
            </Fact>
            <Fact label="Curator's fee" src={at("lens.rules.feeBps; never above 20% (MAX_FEE_BPS)")}>
              {pool.rules.feeBps / 100}% of the gain above the high-water mark, vesting over {pool.rules.vestPeriod} s
            </Fact>
            <Fact label="Curator" src={at("lens.rules.curator")}>
              <a className="addr" href={addressUrl(pool.rules.curator)}>
                {pool.rules.curator}
              </a>
            </Fact>
            <Fact label="New deposits" src={at("lens.closeOnly")}>
              {pool.closeOnly ? "Closed: the strategy left its registry. Withdrawals stay open." : "Open"}
            </Fact>
          </Facts>
        </>
      ) : null}

      <section className="panel exit" aria-labelledby="exit-h">
        <h2 id="exit-h">You can always leave</h2>
        <p>
          The hook has no pause and no exit fee, and no setting, strategy, registry or stale price can stop a withdrawal.
          You get your share of both tokens back, in kind.
        </p>
        <Link className="btn exit" href="/money#withdraw">
          Withdraw my shares
        </Link>
      </section>

      <h2>The contracts</h2>
      <Facts label="Contracts">
        <Fact label="Hook (routed, 0x28C0)" src={facts ? `code present: ${facts.hookHasCode ? "yes" : "no"}, block ${blockNo(facts.block)}` : "deployments/1301.json"}>
          <a className="addr" href={addressUrl(kit.hook)}>{kit.hook}</a>
        </Fact>
        <Fact label="Lens (reads only)" src={facts ? `code present: ${facts.lensHasCode ? "yes" : "no"}, block ${blockNo(facts.block)}` : "deployments/1301.json"}>
          <a className="addr" href={addressUrl(kit.lens)}>{kit.lens}</a>
        </Fact>
        <Fact label="Pool id" src="keccak256 of the pool key, computed here">
          <span className="addr">{liveId}</span>
        </Fact>
      </Facts>
    </>
  );
}
