// WHAT A PERSON IS TOLD when something fails. Found by trying the pages with a real MetaMask: its rejections are plain objects
// ({ code, message, stack }), not Error instances, so a page that only reads `error.message` of an Error said "That did not work" when the person
// had simply pressed Reject. Wallets speak EIP-1193 error codes; this turns them (and anything else thrown) into one plain sentence that says what
// happened and what to do next. It never invents a cause: an error it does not know is shown as the wallet or the network said it.

const text = (e: unknown): string => {
  if (typeof e === "string") return e;
  if (typeof e === "object" && e !== null) {
    const m = (e as { shortMessage?: unknown; message?: unknown }).shortMessage ?? (e as { message?: unknown }).message;
    if (typeof m === "string") return m;
  }
  return "";
};
export const errorCode = (e: unknown): number => {
  if (typeof e === "object" && e !== null) {
    const c = (e as { code?: unknown; cause?: unknown }).code;
    if (typeof c === "number") return c;
    const inner = (e as { cause?: unknown }).cause;
    if (inner && inner !== e) return errorCode(inner);
  }
  return Number.NaN;
};

export function describeError(e: unknown): string {
  const code = errorCode(e);
  const message = text(e);
  if (code === 4001 || /user (rejected|denied|cancel)|rejected the request|you rejected|request rejected|denied (transaction|message)/i.test(message)) return "You declined it in your wallet. Nothing was sent.";
  if (code === -32002 || /already pending|already processing|please wait/i.test(message)) return "Your wallet already has a request open. Finish or close it in your wallet, then try again.";
  if (code === 4100) return "Your wallet has not let this page use that account yet. Connect again and approve.";
  if (code === 4902 || /unrecognized chain|not been added|chain.*(not|isn't).*(added|configured)/i.test(message)) return "Your wallet does not know this network yet. Add it in your wallet, then try again.";
  if (/insufficient funds|exceeds the balance|insufficient balance/i.test(message)) return "Your wallet does not have enough of the network's coin to pay the fee.";
  if (e instanceof Error && e.message) return e.message;
  return message ? message.slice(0, 220) : "That did not work.";
}
