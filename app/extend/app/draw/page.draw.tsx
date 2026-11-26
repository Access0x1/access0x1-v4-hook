import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { Canonical, pageMetadata } from "../../components/page-meta";
import { drawCanRun } from "../../components/site";
import { draw } from "../../deployment";
import { DrawPage } from "../../screens/draw";

export const metadata: Metadata = pageMetadata("draw");

// THIS FILE IS A PAGE ONLY WHILE THE DRAW CAN RUN (twenty-fourth review, as /private): its name ends in "draw.tsx", which next.config.ts lists
// among the page extensions only while the effective draw record can run (draw-runs.mjs: the jar named and deployed with the draw, its badges
// and human check named), so until then `next build extend` builds no /draw/ at all (extend/export-check.mjs checks the real export).
// notFound() stays as a second fence. When it can run, the page as before: it still reads the jar's human() and subId() from the chain
// before it opens anything.
export default function Page() {
  if (!drawCanRun(draw)) notFound();
  return (
    <>
      <Canonical slug="draw" />
      <DrawPage />
    </>
  );
}
