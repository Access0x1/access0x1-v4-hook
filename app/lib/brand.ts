// THE NAME OF THE APP, in one place. An app that starts from these pages gives itself a name in deployment.json (the release hash leaves that
// file out, so a name never changes what the release is) and every page, the title and the footer read it from here. Nothing else in the
// pages says the name, so renaming an app is one value, not a search. The same file may carry "accent": a business's own colour as #rrggbb, validated here and measured into the look's four accent
// roles by lib/accent.ts (a colour that is not a hex colour is ignored, never passed on).

import { parseAccent } from "./accent";
import deploymentJson from "../deployment.json";

const FALLBACK = "Kit pages";
const LONGEST = 40;

/** A display name from deployment.json: spaces collapsed, at most 40 characters; a missing or empty one is the default. */
export function brandName(value: string | null | undefined): string {
  const name = (value ?? "").replace(/\s+/g, " ").trim().slice(0, LONGEST).trim();
  return name.length > 0 ? name : FALLBACK;
}

/**
 * A business's own colour from deployment.json: `#rrggbb` in lower case, or null. Only a `#rgb` or `#rrggbb` value counts (lib/accent.ts parseAccent); anything else, a missing key, a name, a
 * function, a number, is null and the look is shown as it is. It never throws, so a wrong value in the file can never stop a page.
 */
export function brandAccent(value: unknown): string | null {
  const parsed = parseAccent(typeof value === "string" ? value : null);
  return parsed.ok ? parsed.hex : null;
}

export const BRAND = {
  name: brandName((deploymentJson as { displayName?: string | null }).displayName),
  description: "Pages that use the Access0x1 kit three ways (code, API, wallet), pinned and checkable.",
  /** The business's own colour, validated, or null (the look as it is). The accent roles are measured from it in lib/accent.ts and applied by components/kit/brand-accent.tsx. */
  accent: brandAccent((deploymentJson as { accent?: unknown }).accent),
} as const;
