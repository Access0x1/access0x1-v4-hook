"use client";

// THE WALLET, AT THE TOP RIGHT of every page, where people already look for it (Jakob). Not connected: a secondary button (the primary
// action of a page is never the header's). Connected: the short address with a green dot and a word, and a quiet way to disconnect.

import { record } from "../lib/chain";
import { shortHex } from "../lib/design";
import { ActionButton } from "./action-button";
import { Avatar } from "./kit/identity";
import { useAction } from "./use-action";
import { useWallet } from "./wallet-context";

export function ConnectButton() {
  const wallet = useWallet();
  const action = useAction();

  if (wallet.account) {
    const wrong = wallet.wrongNetwork;
    return (
      <div className="wallet" data-connected="true" data-network={wrong ? "wrong" : "ok"}>
        <span className="chip" data-state={wrong ? "unknown" : "ok"}>
          <span className="dot" aria-hidden="true" />
          <Avatar address={wallet.account} size="sm" />
          <span className="sr-only">{wrong ? "Connected, on another network " : "Connected "}</span>
          <code title={wallet.account}>{shortHex(wallet.account)}</code>
        </span>
        {wrong ? (
          <ActionButton
            state={action.state}
            idle="Switch"
            aria-label={`Switch your wallet to ${record.name}`}
            busy="Check your wallet…"
            done="Switched"
            error="Try again"
            title={`Your wallet is on chain ${wallet.chainId}. Switch it to ${record.name} (chain ${record.chainId}).`}
            onClick={() =>
              void action.run(async () => {
                await wallet.switchNetwork();
              })
            }
          />
        ) : (
          <button type="button" className="ghost" onClick={wallet.disconnect}>
            Disconnect
          </button>
        )}
        {wrong && action.failed && action.message && (
          <p className="hint" data-kind="error" role="alert">
            {action.message}
          </p>
        )}
        {wrong && !action.failed && (
          <p className="hint" data-kind="warn" role="status">
            Your wallet is on chain {wallet.chainId}. This page uses {record.name} (chain {record.chainId}).
          </p>
        )}
      </div>
    );
  }
  return (
    <div className="wallet">
      <ActionButton
        state={action.state}
        idle="Connect wallet"
        busy="Check your wallet…"
        done="Connected"
        error="Try again"
        onClick={() =>
          void action.run(async () => {
            await wallet.connect();
          })
        }
      />
      {action.failed && action.message && (
        <p className="hint" data-kind="error" role="alert">
          {action.message}
        </p>
      )}
    </div>
  );
}
