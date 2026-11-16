// audit-qr.browser.js: every QR code a page draws is READ BACK by the browser's own barcode reader, and must hold exactly the text that is printed with it.
//
// tests/qr.test.ts proves the squares lib/qr.ts makes (golden matrices made by another program, every version and level read back byte for byte). This proves what is DRAWN: the codes
// in the QR part (/features/qr, an SVG each, the text printed under it) and in the posts of the Promote part (/features/promote, a canvas each, the link in the words under it), seen
// by a reader that is nothing of ours. On 2026-11-15 (Chromium in the Claude desktop app) it read every code back exactly: the 7 of /features/qr (four levels of repair, the largest size made
// here, text in four scripts) and the 5 of /features/promote, in the square and in the tall shape, in Ledger light and in Mono dark, and the control was caught each time. It is here so the next
// change to the drawing is read the same way.
//
// To run it: serve the app, open /features/qr or /features/promote in a Chromium-based browser (the barcode reader is the browser's, it is not in every browser), paste this whole file into the
// console (or into a tool that runs JavaScript in the page) and read what it returns. It touches no file and sends nothing anywhere.
//
// What it will not do: pass by being skipped. A browser with no barcode reader gives `ok: null` and says why; a page with no code gives `ok: false`; and a control runs first on every run: the
// first code is covered over, and the reader must then fail to give back the text, or the check is said to be unable to fail and the run is not a pass.

(async () => {
  if (!("BarcodeDetector" in window)) return { ok: null, reason: "this browser has no BarcodeDetector, so nothing was read: that is not a pass" };
  const formats = await BarcodeDetector.getSupportedFormats();
  if (!formats.includes("qr_code")) return { ok: null, reason: "this browser's BarcodeDetector does not read QR codes, so nothing was read: that is not a pass" };
  const detector = new BarcodeDetector({ formats: ["qr_code"] });
  const SIZE = 480;
  const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  const read = async (canvas) => (await detector.detect(canvas)).map((found) => found.rawValue);

  /** An SVG code drawn on a canvas at SIZE pixels, with the fills the page really gives it (the tokens decide them, so a look that changed them would be seen). */
  async function fromSvg(svg) {
    const copy = svg.cloneNode(true);
    copy.setAttribute("xmlns", "http://www.w3.org/2000/svg");
    copy.setAttribute("width", String(SIZE));
    copy.setAttribute("height", String(SIZE));
    copy.querySelector(".qr-light")?.setAttribute("fill", getComputedStyle(svg.querySelector(".qr-light")).fill);
    copy.querySelector(".qr-dark")?.setAttribute("fill", getComputedStyle(svg.querySelector(".qr-dark")).fill);
    const url = URL.createObjectURL(new Blob([new XMLSerializer().serializeToString(copy)], { type: "image/svg+xml" }));
    const image = new Image();
    await new Promise((resolve, reject) => {
      image.onload = resolve;
      image.onerror = reject;
      image.src = url;
    });
    const canvas = document.createElement("canvas");
    canvas.width = SIZE;
    canvas.height = SIZE;
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "#ffffff";
    ctx.fillRect(0, 0, SIZE, SIZE);
    ctx.drawImage(image, 0, 0, SIZE, SIZE);
    URL.revokeObjectURL(url);
    return canvas;
  }

  // the posts draw themselves in the browser: wait (a few seconds at most) until every one says it is drawn
  for (let i = 0; i < 50 && [...document.querySelectorAll(".post-card canvas")].some((c) => c.dataset.ready !== "true"); i++) await pause(100);

  const items = [];
  for (const figure of document.querySelectorAll("figure.qr-figure")) {
    const svg = figure.querySelector("svg.qr-code");
    if (svg) items.push({ kind: "qr part", name: svg.getAttribute("aria-label") || "QR code", expected: figure.querySelector(".qr-text")?.textContent ?? null, canvas: await fromSvg(svg) });
  }
  for (const canvas of document.querySelectorAll(".post-card canvas")) {
    const card = canvas.closest(".post-card");
    const links = (card?.querySelector("textarea")?.value ?? "").match(/https?:\/\/\S+/g) ?? [];
    items.push({ kind: `post, ${canvas.width}x${canvas.height}`, name: canvas.getAttribute("aria-label") || "post", expected: links[links.length - 1] ?? null, canvas });
  }
  if (items.length === 0) return { ok: false, reason: "this page draws no QR code, so there was nothing to read" };

  const failures = [];
  for (const item of items) {
    const got = await read(item.canvas);
    if (item.expected === null) failures.push({ kind: item.kind, name: item.name, why: "no printed text to compare it with" });
    else if (got.length !== 1 || got[0] !== item.expected) failures.push({ kind: item.kind, name: item.name, expected: item.expected, got });
  }

  // The control: cover most of the first code, and the reader must not give its text back.
  const first = items[0];
  const covered = document.createElement("canvas");
  covered.width = first.canvas.width;
  covered.height = first.canvas.height;
  const ctx = covered.getContext("2d");
  ctx.drawImage(first.canvas, 0, 0);
  ctx.fillStyle = "#808080";
  ctx.fillRect(covered.width * 0.12, covered.height * 0.12, covered.width * 0.76, covered.height * 0.76);
  const gotCovered = await read(covered);
  const control = { caught: !gotCovered.includes(first.expected), read: gotCovered };

  return { ok: failures.length === 0 && control.caught, checked: items.length, failures, control: control.caught ? "caught: a covered code was not read" : { problem: "a covered code was still read, so this check cannot fail", read: gotCovered } };
})();
