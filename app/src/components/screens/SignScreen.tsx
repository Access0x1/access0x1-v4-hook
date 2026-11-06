"use client";

import { useEffect, useState } from "react";
import { isHex, recoverTypedDataAddress, type Hex } from "viem";
import { useShell } from "@/components/Shell";
import { TxStatus } from "@/components/TxStatus";
import { useLivePool } from "@/components/usePool";
import { useTx } from "@/components/useTx";
import { client, hookAbi, lensAbi, shortError, walletOn1301 } from "@/lib/chain";
import { blockNo, short, utc } from "@/lib/format";
import { intentDigest, intentTypedData, type Intent } from "@/lib/intent";
import { kit, liveId, liveKey, unichainSepolia } from "@/lib/kit";
import { boundsProblem, usdPerEthAtTick } from "@/lib/ticks";

/** The kit's own intent deadline (config.toml run_intent_deadline = 600 seconds). */
const DEFAULT_MINUTES = "10";

export function SignScreen() {
  const { account, connect, refresh } = useShell();
  const { pool, error, facts } = useLivePool();
  const [lowerText, setLowerText] = useState("");
  const [upperText, setUpperText] = useState("");
  const [minutes, setMinutes] = useState(DEFAULT_MINUTES);
  const [frozen, setFrozen] = useState<Intent | null>(null);
  const [lensDigest, setLensDigest] = useState<{ value: Hex; block: bigint } | null>(null);
  const [digestError, setDigestError] = useState<string | null>(null);
  const [sig, setSig] = useState("");
  const [signer, setSigner] = useState<string | null>(null);
  const [signError, setSignError] = useState<string | null>(null);
  const tx = useTx(refresh);

  const centre = pool?.open && pool.price.live ? pool.price.tick : null;
  const lower = /^-?\d+$/.test(lowerText.trim()) ? Number(lowerText.trim()) : null;
  const upper = /^-?\d+$/.test(upperText.trim()) ? Number(upperText.trim()) : null;
  const mins = /^\d+$/.test(minutes.trim()) ? Number(minutes.trim()) : null;

  const boundsNote =
    lower === null || upper === null
      ? "Enter both edges as whole ticks."
      : !pool?.open
        ? "The pool is not open, so it has no bounds yet: the hook refuses any range (UnknownPool)."
        : centre === null
          ? "Chainlink's price is not live for this pool now, so the hook would refuse a move (NoPrice)."
          : boundsProblem(centre, lower, upper, liveKey.tickSpacing, pool.bounds.wMin, pool.bounds.wMax, pool.bounds.oMax);

  // Freeze the intent (nonce from the lens, deadline from now), then ask the lens for its digest of the same values.
  function prepare() {
    if (lower === null || upper === null || mins === null || !pool) return;
    const intent: Intent = {
      poolId: liveId,
      tickLower: lower,
      tickUpper: upper,
      nonce: pool.nonce,
      deadline: BigInt(Math.floor(Date.now() / 1000) + mins * 60),
    };
    setFrozen(intent);
    setSig("");
    setSigner(null);
    setSignError(null);
  }

  useEffect(() => {
    if (!frozen) return;
    let live = true;
    client
      .getBlockNumber()
      .then(async (b) => {
        const v = (await client.readContract({
          address: kit.lens,
          abi: lensAbi,
          functionName: "digest",
          args: [kit.hook, frozen.poolId, frozen.tickLower, frozen.tickUpper, frozen.nonce, frozen.deadline],
          blockNumber: b,
        })) as Hex;
        if (live) {
          setLensDigest({ value: v, block: b });
          setDigestError(null);
        }
      })
      .catch((e) => live && setDigestError(shortError(e)));
    return () => {
      live = false;
    };
  }, [frozen]);

  const localDigest = frozen ? intentDigest(unichainSepolia.id, kit.hook, frozen) : null;
  const same = !!localDigest && !!lensDigest && localDigest === lensDigest.value;

  // Who signed what is pasted or signed, recovered from the same typed data.
  useEffect(() => {
    if (!frozen || !isHex(sig.trim()) || sig.trim().length < 132) return;
    let live = true;
    recoverTypedDataAddress({ ...intentTypedData(unichainSepolia.id, kit.hook, frozen), signature: sig.trim() as Hex })
      .then((a) => live && setSigner(a))
      .catch(() => live && setSigner(null));
    return () => {
      live = false;
    };
  }, [sig, frozen]);
  const shownSigner = frozen && isHex(sig.trim()) && sig.trim().length >= 132 ? signer : null;

  async function sign() {
    if (!account || !frozen || !same) return;
    setSignError(null);
    try {
      const wallet = await walletOn1301(account);
      const s = await wallet.signTypedData({ account, ...intentTypedData(unichainSepolia.id, kit.hook, frozen) });
      setSig(s);
    } catch (e) {
      setSignError(shortError(e));
    }
  }

  const curator = pool?.open ? pool.rules.curator : null;
  const sendProblem = !account
    ? "Connect a wallet to send. Any wallet may send a curator's signed range."
    : !frozen
      ? "Prepare a range first."
      : !isHex(sig.trim()) || sig.trim().length < 132
        ? "Sign the range, or paste the curator's signature."
        : !pool?.open
          ? "The pool is not open: the hook would revert with UnknownPool."
          : shownSigner && curator && shownSigner.toLowerCase() !== curator.toLowerCase()
            ? `This signature is from ${short(shownSigner)}, not the curator ${short(curator)}: the hook would revert with BadSignature. (A Safe curator signs through ERC-1271, which this check cannot see.)`
            : null;

  async function send() {
    if (!account || !frozen) return;
    await tx.run(`Move the range to ${frozen.tickLower}, ${frozen.tickUpper}`, async () => {
      const args = [liveKey, frozen.tickLower, frozen.tickUpper, frozen.deadline, sig.trim() as Hex] as const;
      await client.simulateContract({ account, address: kit.hook, abi: hookAbi, functionName: "execute", args });
      const wallet = await walletOn1301(account);
      return wallet.writeContract({ address: kit.hook, abi: hookAbi, functionName: "execute", args });
    });
  }

  return (
    <>
      <h1>Sign a range as the curator</h1>
      <p className="lede">
        The curator may move the pool&apos;s range by signing it, inside the same bounds the automatic rule obeys. Anyone can
        then send the signature to the hook. A signature is good once: the pool&apos;s nonce goes up with each move.
      </p>
      {error ? <p className="note" role="alert">The lens did not answer: {error}.</p> : null}
      {pool && !pool.open ? (
        <section className="empty">
          <h2>The pool is not open yet</h2>
          <p>
            No curator at block {blockNo(pool.block)}. You can still prepare a range and compare the digests: the lens computes
            the same digest for an unopened pool (nonce {pool.nonce.toString()}). Sending waits until the pool opens.
          </p>
        </section>
      ) : null}

      <section className="panel" aria-labelledby="range-h">
        <h2 id="range-h">The range</h2>
        <p className="small">
          {centre !== null
            ? `Chainlink's tick for this pool now: ${centre} ($${usdPerEthAtTick(centre)} per ETH), lens.price at block ${pool ? blockNo(pool.block) : ""}. The range must contain it.`
            : facts?.tick != null
              ? `Chainlink's ETH/USDC tick from the price source: ${facts.tick} ($${usdPerEthAtTick(facts.tick)} per ETH), block ${blockNo(facts.block)}. The pool's own live price applies once it opens.`
              : "Reading Chainlink's price."}
          {pool?.open ? ` Half-width ${pool.bounds.wMin} to ${pool.bounds.wMax} ticks, middle within ${pool.bounds.oMax + liveKey.tickSpacing} ticks of Chainlink, edges on multiples of ${liveKey.tickSpacing}.` : ""}
        </p>
        <div className="row" style={{ alignItems: "flex-start" }}>
          <label className="field" style={{ flex: "1 1 10rem" }}>
            <span>Lower edge (tick)</span>
            <input inputMode="numeric" value={lowerText} onChange={(e) => setLowerText(e.target.value)} />
            <small>{lower !== null ? `$${usdPerEthAtTick(lower)} per ETH` : " "}</small>
          </label>
          <label className="field" style={{ flex: "1 1 10rem" }}>
            <span>Upper edge (tick)</span>
            <input inputMode="numeric" value={upperText} onChange={(e) => setUpperText(e.target.value)} />
            <small>{upper !== null ? `$${usdPerEthAtTick(upper)} per ETH` : " "}</small>
          </label>
          <label className="field" style={{ flex: "1 1 10rem" }}>
            <span>Good for (minutes)</span>
            <input inputMode="numeric" value={minutes} onChange={(e) => setMinutes(e.target.value)} />
            <small>After this the hook refuses it (IntentExpired).</small>
          </label>
        </div>
        <p className={boundsNote ? "small" : "ok"}>{boundsNote ?? "Inside the pool's bounds at Chainlink's tick now."}</p>
        <button type="button" className="btn quiet" disabled={lower === null || upper === null || mins === null || !pool} onClick={prepare}>
          Prepare this range for signing
        </button>
      </section>

      {frozen ? (
        <section className="panel" aria-labelledby="digest-h">
          <h2 id="digest-h">What you sign</h2>
          <p className="small">
            EIP-712, domain name &quot;Access0x1V4Hook&quot;, version &quot;1&quot;, chain 1301, verifying contract the hook {kit.hook}.
            RangeIntent: pool id {liveId}, ticks {frozen.tickLower} to {frozen.tickUpper}, nonce {frozen.nonce.toString()},
            deadline {frozen.deadline.toString()} ({utc(frozen.deadline)}).
          </p>
          <dl className="facts">
            <div className="fact">
              <dt>Digest built in this page</dt>
              <dd className="addr">
                {localDigest}
                <span className="src">viem hashTypedData</span>
              </dd>
            </div>
            <div className="fact">
              <dt>Digest from the lens</dt>
              <dd className="addr">
                {lensDigest ? lensDigest.value : digestError ? `not read: ${digestError}` : "reading"}
                <span className="src">{lensDigest ? `lens.digest, block ${blockNo(lensDigest.block)}` : "lens.digest"}</span>
              </dd>
            </div>
          </dl>
          <p className={same ? "ok" : "bad"} role="status">
            {lensDigest ? (same ? "The two digests are the same." : "The digests differ: signing is blocked.") : ""}
          </p>
          {!account ? (
            <button type="button" className="btn" onClick={connect}>
              Connect browser wallet
            </button>
          ) : (
            <button type="button" className="btn" disabled={!same} onClick={sign}>
              Sign this range in my wallet
            </button>
          )}
          {signError ? <p className="bad" role="alert">The wallet did not sign: {signError}</p> : null}
          {account && curator && account.toLowerCase() !== curator.toLowerCase() ? (
            <p className="small">The connected wallet is not this pool&apos;s curator ({short(curator)}); the hook accepts only the curator&apos;s signature.</p>
          ) : null}

          <h3>Send it</h3>
          <label className="field" style={{ maxWidth: "48rem" }}>
            <span>Signature</span>
            <textarea value={sig} onChange={(e) => setSig(e.target.value)} spellCheck={false} />
            <small>{shownSigner ? `Signed by ${shownSigner}.` : "Filled in when you sign; or paste the curator's signature for this exact range, nonce and deadline."}</small>
          </label>
          <button type="button" className="btn" disabled={!!sendProblem || tx.busy} onClick={send}>
            Send the signed range to the hook
          </button>
          {sendProblem ? <p className="small">{sendProblem}</p> : null}
          <TxStatus state={tx.state} />
        </section>
      ) : null}
    </>
  );
}
