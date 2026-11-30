// ASK ABOUT MANDATE: the front page's question box. What it sends (lens.ts askHelper, the one network file), how each of the host's
// replies reads, which links in an answer become links, and the box itself as the server draws it. No network: the sender is handed a
// fake fetch that records the call.

import { describe, expect, it } from "vitest";
import { AskPanel, MAX_QUESTION, answerParts, askOutcome } from "../components/ask-panel";
import { ASK_PATH, askHelper } from "../lens";
import { HomePage } from "../screens/home";
import { draw, NOT_DEPLOYED } from "./helpers";

describe("the question is sent to the host site's own route", () => {
  it("POSTs JSON to /api/hook/ask, same origin, no cookies, no cache, and hands back status and body", async () => {
    const seen: { url: string; init: RequestInit }[] = [];
    const r = await askHelper("How do I leave?", [{ role: "user", content: "hi" }, { role: "assistant", content: "hello" }], async (url, init) => {
      seen.push({ url, init });
      return new Response(JSON.stringify({ answer: "Use the exit page." }), { status: 200 });
    });
    expect(ASK_PATH).toBe("/api/hook/ask");
    expect(seen).toHaveLength(1);
    expect(seen[0].url).toBe("/api/hook/ask");
    expect(seen[0].init).toMatchObject({ method: "POST", credentials: "omit", cache: "no-store" });
    expect(JSON.parse(String(seen[0].init.body))).toEqual({ question: "How do I leave?", history: [{ role: "user", content: "hi" }, { role: "assistant", content: "hello" }] });
    expect(r).toEqual({ status: 200, body: { answer: "Use the exit page." } });
  });

  it("a reply that is not JSON comes back with a null body, not a throw", async () => {
    const r = await askHelper("q", [], async () => new Response("<html>502</html>", { status: 502 }));
    expect(r).toEqual({ status: 502, body: null });
  });
});

describe("each reply reads in words", () => {
  it("an answer, and every way of not having one", () => {
    expect(askOutcome(200, { answer: "It adds a fee curve." })).toEqual({ kind: "answer", text: "It adds a fee curve." });
    expect(askOutcome(200, { answer: "  " }).kind).toBe("said");
    const notHere = askOutcome(404, null);
    expect(notHere.kind === "said" && notHere.text).toMatch(/only on access0x1\.com\/hook, not on this copy/);
    expect(askOutcome(429, { message: "Too many questions at once. Try again in a minute." })).toMatchObject({ kind: "said", tone: "warn", text: /Too many/ });
    expect(askOutcome(503, { configured: false, message: "The helper is not switched on yet." })).toMatchObject({ kind: "said", tone: "info", text: "The helper is not switched on yet." });
    expect(askOutcome(503, { error: "done_for_today", message: "The helper has answered all it can for today." })).toMatchObject({ text: /for today/ });
    expect(askOutcome(400, {})).toMatchObject({ text: new RegExp(`${MAX_QUESTION} characters`) });
    expect(askOutcome(0, null)).toMatchObject({ kind: "said", text: /could not answer just now/ });
  });
});

describe("links in an answer", () => {
  it("only links to these pages become links; a trailing full stop stays text; anything else stays plain text", () => {
    expect(answerParts("Read https://access0x1.com/hook/exit. Then leave.")).toEqual([
      { text: "Read " },
      { href: "https://access0x1.com/hook/exit" },
      { text: ". Then leave." },
    ]);
    expect(answerParts("Go to https://evil.example/hook or http://access0x1.com/hook")).toEqual([{ text: "Go to https://evil.example/hook or http://access0x1.com/hook" }]);
    expect(answerParts("https://access0x1.com/hookery.example")).toEqual([{ text: "https://access0x1.com/hookery.example" }]);
    expect(answerParts("https://access0x1.com/hook")).toEqual([{ href: "https://access0x1.com/hook" }]);
    expect(answerParts("(https://access0x1.com/hook/pool)")).toEqual([{ text: "(" }, { href: "https://access0x1.com/hook/pool" }, { text: ")" }]);
  });
});

describe("the box on the front page", () => {
  const html = draw(AskPanel, {});

  it("has a labelled 500-character question box, one Ask button, a live region, and the never-type-a-key line", () => {
    expect(html).toContain("<h2 id=\"ask-title\">Ask about Mandate</h2>");
    expect(html).toMatch(/<label for="ask-question">Your question<\/label>/);
    expect(html).toMatch(/<textarea[^>]*id="ask-question"[^>]*maxLength="500"|<textarea[^>]*maxLength="500"[^>]*id="ask-question"/);
    expect(html.match(/<button\b/g)).toHaveLength(1);
    expect(html).toContain('aria-live="polite"');
    expect(html).toMatch(/Never type a private key, a seed or recovery phrase, or a password/);
    expect(html).toMatch(/can be wrong: the pages and the chain are the record/);
    expect(html).not.toContain('data-primary="true"');
  });

  it("an answer shows its page links as links and nothing else as one", () => {
    const a = draw(AskPanel, { start: { kind: "answer", text: "See https://access0x1.com/hook/money and https://evil.example." } });
    expect(a).toContain('<a href="https://access0x1.com/hook/money">');
    expect(a).not.toContain('href="https://evil.example');
  });

  // the closing "Leaving?" line repeated the exit button at the top of the page (owner, 2026-11-30: less text); the box is the page's last part
  it("is on the front page, after the offer, as the page's last part", () => {
    const home = draw(HomePage, { rec: NOT_DEPLOYED });
    const at = home.indexOf('data-ask-panel="true"');
    expect(at).toBeGreaterThan(-1);
    expect(at).toBeGreaterThan(home.indexOf('aria-labelledby="offer-title"'));
    expect(home).not.toContain("Leaving?");
    expect(home.indexOf("<details", at)).toBe(-1);
  });
});
