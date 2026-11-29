// THE EXPORT SERVED AS access0x1.com SERVES IT, for the browser checks (extend/e2e-anon.mjs, scripts/live-pages-check.mjs): extend/out under
// /hook on 127.0.0.1, with the headers access0x1.com sends (fleet apps/access-com/next.config.ts: the site's policy with the pages' read
// origins, frame-ancestors 'none', and the sandbox page's own policy).
import { createReadStream, existsSync, readFileSync, statSync } from "node:fs";
import { createServer } from "node:http";
import { extname, join, normalize } from "node:path";

/** Serves `out` at http://127.0.0.1:<port>/hook. Resolves to the server and the base address (no trailing slash). */
export async function serveExport(out, port) {
  if (!existsSync(join(out, "anon-rpc-iframe.html"))) throw new Error("no export with the sandbox page: run bash script/build-site.sh first");
  // the pages' own policy, decoded before it is split (an encoded quote, &#x27;, holds a "; ")
  const meta = (readFileSync(join(out, "pool/index.html"), "utf8").match(/http-equiv="Content-Security-Policy" content="([^"]*)"/i)?.[1] ?? "").replace(/&#x27;|&#39;/g, "'");
  const connect = meta.split("; ").find((d) => d.startsWith("connect-src ")) ?? "connect-src 'self'";
  // as access-com's next.config.ts builds them
  const siteCsp = ["default-src 'self'", "script-src 'self' 'unsafe-inline'", "style-src 'self' 'unsafe-inline'", "img-src 'self' blob: data:", "font-src 'self'", connect, "object-src 'none'", "base-uri 'self'", "form-action 'self'", "frame-ancestors 'none'"].join("; ");
  const iframeCsp = ["default-src 'none'", "script-src 'self' 'wasm-unsafe-eval' blob: data:", "worker-src blob: data:", "frame-ancestors 'self'"].join("; ");
  const types = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".json": "application/json", ".txt": "text/plain", ".svg": "image/svg+xml", ".png": "image/png", ".woff2": "font/woff2" };
  const server = createServer((req, res) => {
    const url = new URL(req.url, "http://x");
    if (!url.pathname.startsWith("/hook")) return res.writeHead(404).end();
    let p = normalize(join(out, decodeURIComponent(url.pathname.slice("/hook".length))));
    if (!p.startsWith(out)) return res.writeHead(403).end();
    if (existsSync(p) && statSync(p).isDirectory()) p = join(p, "index.html");
    if (!existsSync(p)) return res.writeHead(404).end();
    const sandbox = url.pathname === "/hook/anon-rpc-iframe.html";
    res.writeHead(200, {
      "content-type": types[extname(p)] ?? "application/octet-stream",
      "content-security-policy": sandbox ? iframeCsp : siteCsp,
      "x-frame-options": sandbox ? "SAMEORIGIN" : "DENY",
      "referrer-policy": sandbox ? "no-referrer" : "strict-origin-when-cross-origin",
      "x-content-type-options": "nosniff",
    });
    createReadStream(p).pipe(res);
  });
  await new Promise((r) => server.listen(port, "127.0.0.1", r));
  return { server, base: `http://127.0.0.1:${port}/hook` };
}
