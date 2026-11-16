// audit-contrast.browser.js: the contrast of the text a page actually shows, in every look and both modes, measured in a browser.
//
// tests/contrast.test.ts measures the colours the stylesheet NAMES. This measures what is DRAWN: for every piece of text on the page it works out the
// colour the text really has and the colour really behind it (laying every translucent layer between them over the page, one on another), and says which
// pairs are under the bar (4.5:1 for text, 3:1 for large text). It found what the token test could not: the options not chosen in a switch of tracks are
// muted text on a track that is the text colour at 8% over the page, and in the Studio look that was 3.99:1.
//
// To run it: serve the app, open a page in a browser, paste this whole file into the console (or into a tool that runs JavaScript in the page) and read
// what it returns. It changes the look and the mode of the page for a moment, and puts them back. It touches no file and sends nothing anywhere.
//
// What it leaves out, and counts as "unknown" so a page cannot pass by being skipped quietly: text over a gradient or a picture (the page's own background
// is the one gradient it knows how to stand in for), and anything that is partly see-through. What it never reads: text a person cannot see (hidden, zero
// size, a closed dialog or menu, a disabled control, the fallback sentence inside a video).

(async () => {
  const LOOKS = ["ledger", "bloom", "studio", "midnight", "paper", "mono"];
  const MODES = ["light", "dark"];
  const SKIP_TAGS = new Set(["SCRIPT", "STYLE", "SVG", "PATH", "OPTION", "NOSCRIPT", "VIDEO", "AUDIO", "CANVAS", "OBJECT"]);

  const number = (s) => (s.endsWith("%") ? parseFloat(s) / 100 : parseFloat(s));
  /** A computed colour as [r, g, b, alpha] with r, g, b from 0 to 255, or null when it is in a form this does not read. */
  const colour = (s) => {
    let m = s.match(/^rgba?\(\s*([\d.]+)[ ,]+([\d.]+)[ ,]+([\d.]+)(?:\s*[,/]\s*([\d.%]+))?\s*\)$/);
    if (m) return [+m[1], +m[2], +m[3], m[4] === undefined ? 1 : number(m[4])];
    m = s.match(/^color\(srgb\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)(?:\s*\/\s*([\d.%]+))?\s*\)$/);
    if (m) return [m[1] * 255, m[2] * 255, m[3] * 255, m[4] === undefined ? 1 : number(m[4])];
    return null;
  };
  const luminance = ([r, g, b]) => {
    const f = (v) => {
      v /= 255;
      return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
  };
  const ratio = (a, b) => {
    const x = luminance(a);
    const y = luminance(b);
    return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
  };

  // nothing moves while it is measured: a colour read in the middle of a transition is neither the old one nor the new one
  const still = document.createElement("style");
  still.textContent = "*,*::before,*::after{transition:none!important;animation:none!important;scroll-behavior:auto!important}";
  document.head.appendChild(still);
  const root = document.documentElement;
  const was = { theme: root.dataset.theme, scheme: root.dataset.scheme };

  const report = [];
  for (const look of LOOKS) {
    for (const mode of MODES) {
      root.dataset.theme = look;
      root.dataset.scheme = mode;
      await new Promise((resolve) => setTimeout(resolve, 60));

      // the page's own colour is what lies under everything that has none of its own (the body's gradient is only a tint on it)
      const probe = document.createElement("div");
      probe.style.background = "var(--color-bg)";
      document.body.appendChild(probe);
      const page = colour(getComputedStyle(probe).backgroundColor) || [255, 255, 255, 1];
      probe.remove();

      /** The colour behind an element: its own and its ancestors' layers laid over the page, or null when a gradient or a picture is in the way. */
      const behind = (element) => {
        const layers = [];
        for (let e = element; e; e = e.parentElement) {
          const style = getComputedStyle(e);
          if (style.backgroundImage !== "none") {
            if (e === document.body || e === root) break;
            return null;
          }
          const c = colour(style.backgroundColor);
          if (!c) return null;
          if (c[3] > 0) layers.push(c);
          if (c[3] >= 1) break;
        }
        let base = page.slice(0, 3);
        for (let i = layers.length - 1; i >= 0; i--) {
          const [r, g, b, a] = layers[i];
          base = [r * a + base[0] * (1 - a), g * a + base[1] * (1 - a), b * a + base[2] * (1 - a)];
        }
        return base;
      };

      let checked = 0;
      let unknown = 0;
      const fails = new Map();
      for (const element of document.querySelectorAll("body *")) {
        if (SKIP_TAGS.has(element.tagName.toUpperCase())) continue;
        if (![...element.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim())) continue;
        const style = getComputedStyle(element);
        if (style.visibility === "hidden" || style.display === "none") continue;
        if (element.closest(".sr-only,[hidden],dialog:not([open]),[popover]:not(:popover-open),[data-disabled]") || element.matches(":disabled")) continue;
        const box = element.getBoundingClientRect();
        if (box.width === 0 || box.height === 0) continue;
        let opacity = 1;
        for (let e = element; e; e = e.parentElement) opacity *= parseFloat(getComputedStyle(e).opacity);
        if (opacity < 0.99) {
          unknown++;
          continue;
        }
        const text = colour(style.color);
        const back = behind(element);
        if (!text || !back) {
          unknown++;
          continue;
        }
        const face = text[3] < 1 ? [0, 1, 2].map((i) => text[i] * text[3] + back[i] * (1 - text[3])) : text.slice(0, 3);
        const size = parseFloat(style.fontSize);
        const weight = parseInt(style.fontWeight, 10) || 400;
        const large = size >= 24 || (size >= 18.66 && weight >= 700);
        const need = large ? 3 : 4.5;
        const got = ratio(face, back);
        checked++;
        if (got < need) {
          const key = `${element.tagName.toLowerCase()}.${typeof element.className === "string" ? element.className.split(" ")[0] : ""} ${got.toFixed(2)}<${need}`;
          if (!fails.has(key)) fails.set(key, (element.textContent || "").trim().slice(0, 28));
        }
      }
      report.push({ look: `${look}/${mode}`, checked, unknown, fails: [...fails].slice(0, 8).map(([key, words]) => `${key} "${words}"`) });
    }
  }

  still.remove();
  if (was.theme === undefined) delete root.dataset.theme;
  else root.dataset.theme = was.theme;
  if (was.scheme === undefined) delete root.dataset.scheme;
  else root.dataset.scheme = was.scheme;

  return { page: location.pathname + location.search, failing: report.filter((r) => r.fails.length), report };
})();
