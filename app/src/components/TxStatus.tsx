import type { TxState } from "@/components/useTx";
import { blockNo } from "@/lib/format";
import { txUrl } from "@/lib/kit";

export function TxStatus({ state }: { state: TxState }) {
  if (state.kind === "idle") return null;
  return (
    <p role="status" aria-live="polite" className={state.kind === "error" || (state.kind === "done" && !state.ok) ? "bad" : "small"}>
      {state.kind === "wallet" ? `${state.what}: confirm it in your wallet.` : null}
      {state.kind === "pending" ? (
        <>
          {state.what}: sent, waiting for a block. <a href={txUrl(state.hash)}>See the transaction</a>
        </>
      ) : null}
      {state.kind === "done" ? (
        <>
          {state.what}: {state.ok ? "done" : "reverted"} in block {blockNo(state.block)}. <a href={txUrl(state.hash)}>See the transaction</a>
        </>
      ) : null}
      {state.kind === "error" ? `${state.what} did not go through: ${state.message}` : null}
    </p>
  );
}
