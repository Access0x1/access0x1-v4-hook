// WHETHER THE DAILY DRAW CAN RUN (twenty-fourth review of G-D4, 2026-11-26): the ONE rule, read by the menu and the footer
// (components/site.ts), the human panel's words (components/world-verify.tsx), the page list of the static export (next.config.ts: the draw
// page is a page only then) and extend/export-check.mjs; script/agent-file.py holds its port (draw_can_run, held to this one by
// extend/tests/agent.test.ts's parity test). The draw record names its jar, the jar was deployed with the draw (tipJar.draw true: a VRF
// coordinator), its badges and human check are both named (read back after G-D5's live sends), and (twenty-fifth review) the jar is SET:
// draw.jarSetAt, a positive integer block number, written into the record by the lead (G-D5) only after the owner's Safe batch was read back
// from the chain at that block (the jar's human() equal to draw.humanCheck and its subId() non-zero; the record names no subId, so none is
// required here). The page itself still reads the jar's human() and subId() from the chain before it opens anything (record.ts `ready`);
// this rule only decides whether the page and every word about it exist. A missing value counts as not named; a jarSetAt that is not a
// positive safe integer (0, negative, a string, a fraction, true) is not set.

const named = (v) => v !== null && v !== undefined;
const block = (v) => typeof v === "number" && Number.isSafeInteger(v) && v > 0;

export function drawCanRun(d) {
  return !!d && typeof d === "object" && named(d.tipJar) && d.tipJar.draw === true && named(d.badges) && named(d.humanCheck) && block(d.jarSetAt);
}
