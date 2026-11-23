// A STAND-IN WALLET FOR A LOCAL FORK ONLY (script/robinhood.sh serve): an EIP-1193 object that forwards to anvil, which impersonates the
// account (anvil --auto-impersonate), so nothing is signed and no key exists. Used by extend/tests/stock-join.fork.test.ts in Node and
// pasted into the browser pane as window.ethereum to drive the money page. Never part of a build (extend/tests/ is not built).
//
// `batch: true` answers like a wallet with EIP-5792 atomic batching ("ready" on the fork's chain) and makes wallet_sendCalls ALL OR NOTHING
// on the fork: a snapshot, every call mined into ONE block, and the snapshot put back if any call failed (status 400, no receipts kept).
// `batch: false` answers like a wallet without it: wallet_sendCalls is "method not supported" (4200), as MetaMask's older versions say.
// Every prompt the page causes is counted in `prompts`: an eth_sendTransaction or a wallet_sendCalls.

export function makeForkWallet({ rpc, from, batch }) {
  let id = 0;
  const call = async (method, params = []) => {
    const r = await fetch(rpc, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: ++id, method, params }) });
    const j = await r.json();
    if (j.error) throw Object.assign(new Error(j.error.message), { code: j.error.code, data: j.error.data });
    return j.result;
  };
  const batches = new Map();
  const prompts = [];
  // In a batch the later calls are not estimated (anvil would estimate them before the earlier ones run): they carry a fixed 5,000,000 gas.
  // the page's own gas limit goes through as it was asked (stocks.ts gasWithRoom), as a wallet does
  const send = (tx, gas) => call("eth_sendTransaction", [{ from, to: tx.to, data: tx.data, value: tx.value ?? "0x0", ...(gas ?? tx.gas ? { gas: gas ?? tx.gas } : {}) }]);
  const wallet = {
    prompts,
    async request({ method, params }) {
      switch (method) {
        case "eth_requestAccounts":
        case "eth_accounts":
          return [from];
        case "eth_chainId":
          return call("eth_chainId");
        case "wallet_switchEthereumChain":
          return null;
        case "wallet_getCapabilities": {
          const chain = await call("eth_chainId");
          return batch ? { [chain]: { atomic: { status: "ready" } } } : {};
        }
        case "eth_signTypedData_v4":
          // anvil signs for its own dev accounts only: an impersonated account has no key, so it cannot sign
          prompts.push({ method, calls: [] });
          return call(method, params);
        case "eth_sendTransaction":
          prompts.push({ method, calls: [params[0]] });
          return send(params[0]);
        case "wallet_sendCalls": {
          if (!batch) throw Object.assign(new Error("wallet_sendCalls is not supported"), { code: 4200 });
          const body = params[0];
          prompts.push({ method, calls: body.calls });
          const snap = await call("evm_snapshot");
          await call("evm_setAutomine", [false]);
          const hashes = [];
          try {
            for (const c of body.calls) hashes.push(await send(c, "0x4c4b40"));
            await call("evm_mine");
          } finally {
            await call("evm_setAutomine", [true]);
          }
          const receipts = await Promise.all(hashes.map((h) => call("eth_getTransactionReceipt", [h])));
          const ok = receipts.every((r) => r && r.status === "0x1");
          if (!ok) await call("evm_revert", [snap]);
          const key = `batch-${batches.size + 1}`;
          batches.set(key, ok ? { status: 200, receipts: receipts.map((r) => ({ transactionHash: r.transactionHash, status: r.status, blockNumber: r.blockNumber })) } : { status: 400, receipts: [] });
          return { id: key };
        }
        case "wallet_getCallsStatus":
          return batches.get(params[0]) ?? null;
        default:
          return call(method, params ?? []);
      }
    },
    on() {},
    removeListener() {},
  };
  return wallet;
}
