"use client";

import { useEffect, useState } from "react";
import { isAddress, parseUnits, type Address } from "viem";
import { useShell } from "@/components/Shell";
import { TxStatus } from "@/components/TxStatus";
import { useLivePool } from "@/components/usePool";
import { useTx } from "@/components/useTx";
import { client, erc20Abi, hookAbi, shortError, walletOn1301 } from "@/lib/chain";
import { amount, blockNo } from "@/lib/format";
import { ETH_DECIMALS, kit, liveId, liveKey, switches, USDC, USDC_DECIMALS } from "@/lib/kit";

/** The margin the kit's own scripts use around an expected amount (config.toml run_share_margin_bps = 100). */
const MARGIN_BPS = 100n;
const shareId = BigInt(liveId);

type Mine = { block: bigint; shares: bigint; supply: bigint; eth: bigint; usdc: bigint; allowance: bigint };

function parse(v: string, decimals: number): bigint | null {
  try {
    if (!/^\d+(\.\d+)?$/.test(v.trim())) return null;
    return parseUnits(v.trim(), decimals);
  } catch {
    return null;
  }
}

export function MoneyScreen() {
  const { account, connect, refresh } = useShell();
  const { pool, error } = useLivePool();
  const [mine, setMine] = useState<Mine | null>(null);
  const [mineError, setMineError] = useState<string | null>(null);
  const block = pool?.block;

  useEffect(() => {
    if (!account || block === undefined) return;
    let live = true;
    Promise.all([
      client.readContract({ address: kit.hook, abi: hookAbi, functionName: "balanceOf", args: [account, shareId], blockNumber: block }),
      client.readContract({ address: kit.hook, abi: hookAbi, functionName: "totalSupply", args: [shareId], blockNumber: block }),
      client.getBalance({ address: account, blockNumber: block }),
      client.readContract({ address: USDC, abi: erc20Abi, functionName: "balanceOf", args: [account], blockNumber: block }),
      client.readContract({ address: USDC, abi: erc20Abi, functionName: "allowance", args: [account, kit.hook], blockNumber: block }),
    ])
      .then(([shares, supply, eth, usdc, allowance]) => {
        if (live) setMine({ block, shares: shares as bigint, supply: supply as bigint, eth, usdc, allowance });
      })
      .catch((e) => live && setMineError(shortError(e)));
    return () => {
      live = false;
    };
  }, [account, block]);

  const open = !!pool?.open;

  return (
    <>
      <h1>Put money in, take it out</h1>
      <p className="lede">
        You buy shares of the pool&apos;s one range with ETH and USDC, and sell them back for your part of both tokens.
        Selling never needs anyone&apos;s permission and has no fee.
      </p>

      {error ? (
        <p className="note" role="alert">
          The lens did not answer: {error}.
        </p>
      ) : null}
      {pool && !open ? (
        <section className="empty">
          <h2>The pool is not open yet</h2>
          <p>
            lens.rules shows no curator at block {blockNo(pool.block)}, so the hook would refuse a deposit (UnknownPool) and
            nobody holds shares to withdraw. Both forms are here so you can see what they ask for; their buttons wait until the
            pool opens.
          </p>
        </section>
      ) : null}

      {!account ? (
        <div className="panel">
          <p>Connect a browser wallet to see your shares and balances on Unichain Sepolia.</p>
          <button type="button" className="btn" onClick={connect}>
            Connect browser wallet
          </button>
        </div>
      ) : mineError ? (
        <p className="note" role="alert">Your balances could not be read: {mineError}</p>
      ) : mine ? (
        <dl className="facts" aria-label="Your balances">
          <div className="fact">
            <dt>Your shares</dt>
            <dd>
              {mine.shares.toString()} of {mine.supply.toString()}
              <span className="src">hook.balanceOf and totalSupply (ERC-6909 id = pool id), block {blockNo(mine.block)}</span>
            </dd>
          </div>
          <div className="fact">
            <dt>Your ETH</dt>
            <dd>
              {amount(mine.eth, ETH_DECIMALS, "ETH")}
              <span className="src">eth_getBalance, block {blockNo(mine.block)}</span>
            </dd>
          </div>
          <div className="fact">
            <dt>Your USDC</dt>
            <dd>
              {amount(mine.usdc, USDC_DECIMALS, "USDC")}
              <span className="src">USDC balanceOf, block {blockNo(mine.block)}</span>
            </dd>
          </div>
        </dl>
      ) : (
        <p className="small">Reading your balances.</p>
      )}

      <Withdraw account={account} open={open} mine={mine} holdings={pool?.holdings ?? null} onDone={refresh} />
      <Deposit account={account} open={open} closeOnly={!!pool?.closeOnly} credential={pool?.rules.credential ?? null} mine={mine} holdings={pool?.holdings ?? null} onDone={refresh} />
    </>
  );
}

function share(total: bigint, shares: bigint, supply: bigint) {
  return supply === 0n ? 0n : (total * shares) / supply;
}

function Withdraw({
  account,
  open,
  mine,
  holdings,
  onDone,
}: {
  account: Address | null;
  open: boolean;
  mine: Mine | null;
  holdings: [bigint, bigint] | null;
  onDone: () => void;
}) {
  const [sharesText, setSharesText] = useState("");
  const [to, setTo] = useState("");
  const [bankOpen, setBankOpen] = useState(false);
  const tx = useTx(onDone);

  const shares = sharesText.trim() === "" ? (mine?.shares ?? 0n) : /^\d+$/.test(sharesText.trim()) ? BigInt(sharesText.trim()) : null;
  const est0 = mine && holdings && shares !== null ? share(holdings[0], shares, mine.supply) : 0n;
  const est1 = mine && holdings && shares !== null ? share(holdings[1], shares, mine.supply) : 0n;
  const min0 = (est0 * (10000n - MARGIN_BPS)) / 10000n;
  const min1 = (est1 * (10000n - MARGIN_BPS)) / 10000n;
  const recipient = (to.trim() || account || "") as Address;

  const problem = !account
    ? "Connect a wallet first."
    : !open
      ? "The pool is not open, so there is nothing to withdraw."
      : shares === null
        ? "Shares must be a whole number."
        : shares === 0n
          ? "You hold no shares of this pool."
          : mine && shares > mine.shares
            ? `You hold ${mine.shares.toString()} shares.`
            : !isAddress(recipient)
              ? "The receiving address is not a valid address."
              : null;

  async function send() {
    if (!account || shares === null) return;
    await tx.run(`Withdraw ${shares.toString()} shares`, async () => {
      const args = [liveKey, shares, min0, min1, recipient] as const;
      await client.simulateContract({ account, address: kit.hook, abi: hookAbi, functionName: "withdraw", args });
      const wallet = await walletOn1301(account);
      return wallet.writeContract({ address: kit.hook, abi: hookAbi, functionName: "withdraw", args });
    });
  }

  return (
    <section className="panel exit" id="withdraw" aria-labelledby="withdraw-h">
      <h2 id="withdraw-h">Withdraw</h2>
      <p>
        Sell shares for your part of the range and of the tokens waiting beside it, paid in ETH and USDC. No pause, no fee,
        no gate: it works in every state of the pool.
      </p>
      <label className="field">
        <span>Shares to sell</span>
        <input inputMode="numeric" value={sharesText} placeholder={mine ? `${mine.shares.toString()} (all of yours)` : "all of yours"} onChange={(e) => setSharesText(e.target.value)} aria-describedby="w-est" />
        <small id="w-est">
          {mine && holdings && shares
            ? `Expected about ${amount(est0, ETH_DECIMALS, "ETH")} and ${amount(est1, USDC_DECIMALS, "USDC")} (your share of lens.holdings, block ${blockNo(mine.block)}). The transaction reverts if you would get less than 99% of either: ${amount(min0, ETH_DECIMALS, "ETH")}, ${amount(min1, USDC_DECIMALS, "USDC")}.`
            : "Leave empty to sell all of your shares."}
        </small>
      </label>
      <label className="field">
        <span>Send the tokens to</span>
        <input value={to} placeholder={account ?? "your wallet"} onChange={(e) => setTo(e.target.value)} spellCheck={false} autoComplete="off" />
        <small>Leave empty to receive them in the connected wallet.</small>
      </label>
      <div className="row">
        <button type="button" className="btn exit" disabled={!!problem || tx.busy} onClick={send} aria-describedby="w-why">
          Withdraw {shares !== null && shares > 0n ? `${shares.toString()} shares` : "my shares"}
        </button>
        <button type="button" className="btn quiet" aria-expanded={bankOpen} aria-controls="bank" onClick={() => setBankOpen((o) => !o)}>
          To my bank
        </button>
      </div>
      {problem ? (
        <p id="w-why" className="small">
          {problem}
        </p>
      ) : null}
      <TxStatus state={tx.state} />
      {bankOpen ? <ToMyBank onUseAddress={(a) => setTo(a)} /> : null}
    </section>
  );
}

/**
 * The "to my bank" seam. With NEXT_PUBLIC_PRIVY_PAYOUTS off (the default) it shows the path that needs no one to hold
 * your money: the withdrawal goes straight to an exchange deposit address you paste, or you open a hosted off-ramp.
 * Nothing here is wired to Privy.
 */
function ToMyBank({ onUseAddress }: { onUseAddress: (a: string) => void }) {
  const [paste, setPaste] = useState("");
  const valid = isAddress(paste.trim());
  return (
    <div id="bank" className="panel" style={{ marginTop: "1rem" }}>
      <h3>Get it to a bank account</h3>
      {switches.privyPayouts ? (
        <p className="note">
          NEXT_PUBLIC_PRIVY_PAYOUTS is on, but bank payouts are not wired in this build. Use one of the two paths below.
        </p>
      ) : null}
      <p>
        This app never holds your money, so it cannot send it to a bank itself. Two ways that keep it that way:
      </p>
      <label className="field">
        <span>1. Withdraw straight to an exchange deposit address</span>
        <input value={paste} onChange={(e) => setPaste(e.target.value)} placeholder="0x… from your exchange's deposit page" spellCheck={false} autoComplete="off" />
        <small>
          Paste the deposit address your exchange shows for this network. The exchange must accept both ETH and USDC on it;
          you then sell and withdraw to your bank there. On this testnet no exchange accepts these tokens.
        </small>
      </label>
      <div className="row">
        <button type="button" className="btn quiet" disabled={!valid} onClick={() => onUseAddress(paste.trim())}>
          Send my withdrawal to this address
        </button>
      </div>
      <h3>2. Open a hosted off-ramp</h3>
      {switches.offRampUrl ? (
        <p>
          <a className="btn quiet" href={switches.offRampUrl} target="_blank" rel="noopener noreferrer">
            Open the off-ramp in a new tab
          </a>
        </p>
      ) : (
        <p className="small">No off-ramp is set for this build (NEXT_PUBLIC_OFFRAMP_URL is empty).</p>
      )}
    </div>
  );
}

function Deposit({
  account,
  open,
  closeOnly,
  credential,
  mine,
  holdings,
  onDone,
}: {
  account: Address | null;
  open: boolean;
  closeOnly: boolean;
  credential: Address | null;
  mine: Mine | null;
  holdings: [bigint, bigint] | null;
  onDone: () => void;
}) {
  const [sharesText, setSharesText] = useState("");
  const [max0Text, setMax0Text] = useState("");
  const [max1Text, setMax1Text] = useState("");
  const tx = useTx(onDone);

  const shares = /^\d+$/.test(sharesText.trim()) ? BigInt(sharesText.trim()) : null;
  const first = !mine || mine.supply === 0n;
  const up = (x: bigint) => (x * (10000n + MARGIN_BPS) + 9999n) / 10000n;
  const need0 = !first && shares && holdings && mine ? up(share(holdings[0], shares, mine.supply)) : null;
  const need1 = !first && shares && holdings && mine ? up(share(holdings[1], shares, mine.supply)) : null;
  const max0 = max0Text.trim() ? parse(max0Text, ETH_DECIMALS) : need0;
  const max1 = max1Text.trim() ? parse(max1Text, USDC_DECIMALS) : need1;
  const gated = !!credential && credential !== "0x0000000000000000000000000000000000000000";
  const needsApproval = mine && max1 !== null && mine.allowance < max1;

  const problem = !account
    ? "Connect a wallet first."
    : !open
      ? "The pool is not open yet."
      : closeOnly
        ? "This pool takes no new money: its strategy left the registry. Withdrawals stay open."
        : shares === null || shares === 0n
          ? "Enter how many shares to buy, as a whole number."
          : first && shares <= 1000n
            ? "The first deposit must be more than 1000 shares: 1000 are locked for ever (MIN_SHARES)."
            : max0 === null || max1 === null
              ? "Enter the most ETH and USDC you will pay."
              : mine && max0 > mine.eth
                ? "You have less ETH than the most you would pay."
                : mine && max1 > mine.usdc
                  ? "You have less USDC than the most you would pay."
                  : null;

  async function approve() {
    if (!account || max1 === null) return;
    await tx.run(`Approve ${amount(max1, USDC_DECIMALS, "USDC")} for the hook`, async () => {
      const wallet = await walletOn1301(account);
      return wallet.writeContract({ address: USDC, abi: erc20Abi, functionName: "approve", args: [kit.hook, max1] });
    });
  }

  async function send() {
    if (!account || shares === null || max0 === null || max1 === null) return;
    await tx.run(`Deposit for ${shares.toString()} shares`, async () => {
      const args = [liveKey, shares, max0, max1] as const;
      await client.simulateContract({ account, address: kit.hook, abi: hookAbi, functionName: "deposit", args, value: max0 });
      const wallet = await walletOn1301(account);
      return wallet.writeContract({ address: kit.hook, abi: hookAbi, functionName: "deposit", args, value: max0 });
    });
  }

  return (
    <section className="panel" aria-labelledby="deposit-h">
      <h2 id="deposit-h">Deposit</h2>
      <p>
        Buy shares by paying both tokens at the pool&apos;s current mix. You send at most the amounts below; the hook takes what
        the shares cost and sends any unused ETH back in the same transaction. USDC needs an approval first.
      </p>
      {gated ? (
        <p className="note">
          This pool lets in only holders of a credential from {credential}.
          {switches.world ? " NEXT_PUBLIC_WORLD is on, but the World ID check is not wired in this build." : ""}
        </p>
      ) : null}
      <label className="field">
        <span>Shares to buy</span>
        <input inputMode="numeric" value={sharesText} onChange={(e) => setSharesText(e.target.value)} />
        <small>
          {first
            ? "No shares exist yet: the first deposit sets the share unit (shares = liquidity), and 1000 of them are locked for ever."
            : `There are ${mine?.supply.toString()} shares now.`}
        </small>
      </label>
      <label className="field">
        <span>Most ETH to pay</span>
        <input inputMode="decimal" value={max0Text} placeholder={need0 !== null ? amount(need0, ETH_DECIMALS, "ETH") : "e.g. 0.01"} onChange={(e) => setMax0Text(e.target.value)} />
        <small>{need0 !== null ? "Suggested: your share of the pool's ETH plus 1%." : first ? "A first deposit's cost cannot be read from the deployed lens; set your own limit." : ""}</small>
      </label>
      <label className="field">
        <span>Most USDC to pay</span>
        <input inputMode="decimal" value={max1Text} placeholder={need1 !== null ? amount(need1, USDC_DECIMALS, "USDC") : "e.g. 25"} onChange={(e) => setMax1Text(e.target.value)} />
        <small>{need1 !== null ? "Suggested: your share of the pool's USDC plus 1%." : ""}</small>
      </label>
      <div className="row">
        {needsApproval ? (
          <button type="button" className="btn quiet" disabled={!!problem || tx.busy} onClick={approve}>
            Approve {max1 !== null ? amount(max1, USDC_DECIMALS, "USDC") : "USDC"} for the hook
          </button>
        ) : null}
        <button type="button" className="btn" disabled={!!problem || !!needsApproval || tx.busy} onClick={send}>
          Deposit for {shares ? `${shares.toString()} shares` : "shares"}
        </button>
      </div>
      {problem ? <p className="small">{problem}</p> : needsApproval ? <p className="small">Approve the USDC first; the deposit button opens after it lands.</p> : null}
      <TxStatus state={tx.state} />
    </section>
  );
}
