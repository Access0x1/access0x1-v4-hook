// The claim page, as one self-contained HTML file: the merchant takes what it is owed through its OWN wallet.
//
// It needs no server and no framework. It makes no network request of its own: the only thing it talks to is the wallet
// the person already has in their browser. It shows the exact call before anything is sent, the same call as a Foundry
// command and as a block-explorer "write" recipe, so the promise "you can always get your money" does not rest on any
// server or domain of ours. Its own content policy sits in a meta tag (a static host cannot set headers) and allows only
// its own inline script and style, by hash; it allows no connections at all.
//
// public/claim.html is generated from kit.record.json by `node scripts/build-claim.mjs` and checked by a test.

import { createHash } from "node:crypto";
import { encodeFunctionData, parseAbi } from "viem";

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const cspHash = (text) => `'sha256-${createHash("sha256").update(text).digest("base64")}'`;

/**
 * @param {{ chainId: number, name: string, rpc: string, explorer: string, lanes: { address: string }, usdc: { address: string } }} rec
 * @returns {string}
 */
export function claimPage(rec) {
  const data = encodeFunctionData({ abi: parseAbi(["function claim(address asset)"]), functionName: "claim", args: [rec.usdc.address] });
  const chainHex = `0x${rec.chainId.toString(16)}`;
  const cast = `cast send ${rec.lanes.address} "claim(address)" ${rec.usdc.address} --rpc-url ${rec.rpc} --account <your keystore name>`;
  const explorer = `${rec.explorer}/address/${rec.lanes.address}#writeProxyContract`;

  // The same design rules as the app (app/globals.css), small enough to hash: 48 px targets, a raised button with a thickness that is squashed
  // when pressed, four poses (idle, busy, done, error) drawn by [data-state], nothing longer than 400 ms, and all motion only for people who
  // have not asked for less. The first @media is the dark palette: tests/contrast.test.ts splits the stylesheet there.
  const style =
    ":root{--bg:#f5f5f7;--surface:#ffffff;--fg:#1d1d1f;--muted:#6e6e73;--line:#86868b;--accent:#0066cc;--accent-fg:#ffffff;--ok:#166534;--ok-bg:#ecfdf3;--bad:#991b1b;--bad-bg:#fef0f0;--edge:3px;--hit:3rem;--ease-out:cubic-bezier(.22,1,.36,1);--ease-in:cubic-bezier(.64,0,.78,0);--ease-overshoot:cubic-bezier(.34,1.56,.64,1)}" +
    "@media(prefers-color-scheme:dark){:root{--bg:#000000;--surface:#1c1c1e;--fg:#f5f5f7;--muted:#a1a1a6;--line:#6e6e73;--accent:#2997ff;--accent-fg:#000000;--ok:#86efac;--ok-bg:#052e16;--bad:#fca5a5;--bad-bg:#450a0a}}" +
    "body{margin:0;background:var(--bg);color:var(--fg);font:1rem/1.55 system-ui,sans-serif}" +
    "main{max-width:42rem;margin:0 auto;padding:1.5rem 1rem 3rem}" +
    "h1{font:700 clamp(2rem,1.35rem + 2.8vw,3rem)/1.07 -apple-system,BlinkMacSystemFont,\"SF Pro Display\",\"Segoe UI\",Roboto,system-ui,sans-serif;letter-spacing:-.03em;text-wrap:balance;margin:2.5rem 0 .5rem}" +
    ".panel{margin:1.5rem 0;padding:1.5rem;background:var(--surface);border:1px solid var(--line);border-radius:24px;box-shadow:0 1px 2px rgb(0 0 0/.1),inset 0 1px 0 rgb(255 255 255/.5)}" +
    ".panel>:first-child{margin-top:0}.panel>:last-child{margin-bottom:0}" +
    "code,pre{font:.875rem/1.5 ui-monospace,monospace;overflow-wrap:anywhere;white-space:pre-wrap}" +
    "pre{border:1px solid var(--line);border-radius:8px;padding:.75rem}" +
    "dt{color:var(--muted);margin-top:.75rem}dd{margin:0}" +
    "button{display:inline-flex;align-items:center;justify-content:center;min-height:var(--hit);padding:0 1.5rem;border:0;border-radius:999px;background:var(--accent);color:var(--accent-fg);font:inherit;font-weight:600;cursor:pointer;touch-action:manipulation;transform-origin:50% 100%;box-shadow:0 var(--edge) 0 color-mix(in srgb,var(--accent) 58%,#000),0 6px 14px -4px rgb(15 23 42/.25),inset 0 1px 0 rgb(255 255 255/.45)}" +
    "button:hover:not(:disabled):not(:active){transform:translateY(-2px)}" +
    "button:active:not(:disabled){transform:translateY(var(--edge)) scale(1.02,.96);box-shadow:0 0 0 transparent,0 1px 2px rgb(15 23 42/.2)}" +
    "button:disabled{opacity:.6;cursor:not-allowed;box-shadow:none}" +
    "button[data-state=busy]{cursor:progress;transform:translateY(2px)}" +
    "button[data-state=done]{background:var(--ok);color:var(--ok-bg);box-shadow:0 var(--edge) 0 color-mix(in srgb,var(--ok) 58%,#000)}" +
    "button[data-state=error]{background:var(--bad);color:var(--bad-bg);box-shadow:0 var(--edge) 0 color-mix(in srgb,var(--bad) 58%,#000)}" +
    "a{color:var(--accent);text-underline-offset:.2em}" +
    "a:focus-visible,button:focus-visible{outline:3px solid var(--accent);outline-offset:3px}" +
    "@media(prefers-reduced-motion:no-preference){" +
    "button{transition:transform .22s var(--ease-overshoot),box-shadow .14s var(--ease-out),background-color .14s var(--ease-out),color .14s var(--ease-out)}" +
    "button:active:not(:disabled){transition-duration:.08s,.08s,.14s,.14s;transition-timing-function:var(--ease-in),var(--ease-in),var(--ease-out),var(--ease-out)}" +
    "button[data-state=busy]{animation:windup .14s ease-in-out both}" +
    "button[data-state=done]{animation:pop .36s var(--ease-out) both}" +
    "button[data-state=error]{animation:shake .36s ease-in-out both}" +
    "@keyframes windup{45%{transform:translateY(3px) scale(1.03,.95)}}" +
    "@keyframes pop{0%{transform:scale(.6);opacity:0}55%{transform:scale(1.12);opacity:1}80%{transform:scale(.97)}100%{transform:scale(1);opacity:1}}" +
    "@keyframes shake{0%,100%{transform:translateX(0)}15%{transform:translateX(-6px)}35%{transform:translateX(6px)}55%{transform:translateX(-4px)}75%{transform:translateX(3px)}}" +
    "}" +
    "@media(prefers-reduced-motion:reduce){*,*::before,*::after{animation-duration:.01ms!important;animation-iteration-count:1!important;transition-duration:.01ms!important}}";

  const script =
    "(function(){" +
    `var TO=${JSON.stringify(rec.lanes.address)},DATA=${JSON.stringify(data)},CHAIN=${rec.chainId},CHAIN_HEX=${JSON.stringify(chainHex)};` +
    "var btn=document.getElementById('go'),msg=document.getElementById('msg'),who=document.getElementById('from'),from=null,eth=window.ethereum;" +
    "function say(t){msg.textContent=t}" +
    "function pose(s,t){btn.dataset.state=s;if(t)btn.textContent=t}" +
    "function settle(){setTimeout(function(){if(btn.dataset.state==='error')pose('idle',from?'Send this call':'Connect your wallet')},700)}" +
    "if(!eth){say('No wallet was found in this browser. Use the command above from your own terminal, or add a wallet and reload.');return}" +
    "btn.disabled=false;" +
    "btn.addEventListener('click',function(){" +
    "if(btn.dataset.state==='busy')return;" +
    "if(!from){pose('busy','Check your wallet…');" +
    "eth.request({method:'eth_requestAccounts'}).then(function(a){from=a[0];return eth.request({method:'eth_chainId'})})" +
    ".then(function(id){if(parseInt(id,16)!==CHAIN)return eth.request({method:'wallet_switchEthereumChain',params:[{chainId:CHAIN_HEX}]})})" +
    ".then(function(){who.textContent=from;pose('idle','Send this call');say('Check the call above, then send it. It only works from the wallet that is your payout address.')})" +
    ".catch(function(e){from=null;pose('error','Try again');settle();say(e&&e.message?e.message:'The wallet did not connect.')});return}" +
    "pose('busy','Check your wallet…');" +
    "eth.request({method:'eth_chainId'}).then(function(id){if(parseInt(id,16)!==CHAIN)throw new Error('Your wallet is on another network. Switch it to '+CHAIN+' first: nothing was sent.');" +
    "return eth.request({method:'eth_sendTransaction',params:[{from:from,to:TO,data:DATA,value:'0x0'}]})})" +
    ".then(function(h){pose('done','Sent');say('Sent. Transaction '+h);btn.disabled=true})" +
    ".catch(function(e){pose('error','Try again');settle();say(e&&e.message?e.message:'The wallet refused.')})" +
    "})})();";

  const csp = `default-src 'none'; script-src ${cspHash(script)}; style-src ${cspHash(style)}; base-uri 'none'; form-action 'none'`;

  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="${esc(csp)}">
<title>Claim what you are owed</title>
<style>${style}</style>
</head>
<body>
<main>
<h1>Claim what you are owed</h1>
<p>This page needs no server. It talks to nothing but your own wallet, and it shows you the exact call before it sends it. Use it with the wallet that is your merchant's payout address: <code>claim</code> pays out what that wallet is owed.</p>
<section class="panel">
<h2>The call</h2>
<dl>
<dt>Network</dt><dd>${esc(rec.name)}, chain id ${rec.chainId}</dd>
<dt>To (the lanes contract)</dt><dd><code>${esc(rec.lanes.address)}</code></dd>
<dt>Function</dt><dd><code>claim(address asset)</code> with the asset <code>${esc(rec.usdc.address)}</code> (USDC)</dd>
<dt>Data</dt><dd><code>${esc(data)}</code></dd>
<dt>Value</dt><dd>0</dd>
<dt>From</dt><dd><code id="from">not connected yet</code></dd>
</dl>
<p><button id="go" type="button" disabled data-state="idle">Connect your wallet</button></p>
<p id="msg" role="status"></p>
</section>
<h2>Without this page</h2>
<p>The same call as a Foundry command:</p>
<pre>${esc(cast)}</pre>
<p>Or in a block explorer: open <a href="${esc(explorer)}">the lanes contract's Write tab</a>, connect your wallet, choose <code>claim</code>, enter <code>${esc(rec.usdc.address)}</code> as the asset and write.</p>
<p><a href="/">Back to the app</a></p>
</main>
<script>${script}</script>
</body>
</html>
`;
}
