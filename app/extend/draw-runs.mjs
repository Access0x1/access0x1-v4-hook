// WHETHER THE DAILY DRAW CAN RUN (twenty-fourth review of G-D4, 2026-11-26): the ONE rule, read by the menu and the footer
// (components/site.ts), the human panel's words (components/world-verify.tsx), the page list of the static export (next.config.ts: the draw
// page is a page only then) and extend/export-check.mjs. The draw record names its jar, the jar was deployed with the draw (tipJar.draw
// true: a VRF coordinator), and its badges and human check are both named (read back after G-D5's live sends). The page itself still reads
// the jar's human() and subId() from the chain before it opens anything (record.ts `ready`); this rule only decides whether the page and
// every word about it exist. A missing value counts as not named.

const named = (v) => v !== null && v !== undefined;

export function drawCanRun(d) {
  return !!d && typeof d === "object" && named(d.tipJar) && d.tipJar.draw === true && named(d.badges) && named(d.humanCheck);
}
