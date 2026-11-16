// THE LOGIC OF PICTURES AND VIDEO, with no React in it so a test can walk every path. The components (components/kit/picture.tsx, gallery.tsx,
// video.tsx) only draw what these functions decide.
//
// Pictures and video are where a page most easily breaks a person's trust or a person's data, so the rules are written down here and held by
// tests/media.test.ts and tests/kit-pages.test.ts:
//   - A picture keeps its shape before it arrives (an aspect ratio, so nothing jumps) and says so when it cannot be shown.
//   - A picture is described in words, or says it is decorative: the type refuses neither (components/kit/picture.tsx).
//   - A group is at most five (Miller): a mosaic is one large picture and four small; the rest are behind "Show all".
//   - A video never starts by itself and fetches nothing until it is played (preload none); it has a place for captions; there is no
//     third-party embed (CROPS: a player that loads someone else's script tells that someone who watches what).

export const RATIOS = ["1/1", "4/3", "3/2", "16/9"] as const;
export type Ratio = (typeof RATIOS)[number];
export const isRatio = (value: unknown): value is Ratio => RATIOS.some((r) => r === value);

export type PictureState = "none" | "loading" | "ready" | "failed";

/** What a picture frame shows: nothing yet (no source), the placeholder while it loads, the picture, or the reason it cannot be shown. */
export function pictureState(input: { src?: string | null; loaded: boolean; failed: boolean }): PictureState {
  if (!input.src) return "none";
  if (input.failed) return "failed";
  return input.loaded ? "ready" : "loading";
}

export type VideoState = "none" | "ready" | "failed";

/** What a video frame shows: nothing yet, the player, or the reason it cannot play. */
export function videoState(input: { src?: string | null; failed: boolean }): VideoState {
  if (!input.src) return "none";
  return input.failed ? "failed" : "ready";
}

/** A mosaic shows one large picture and four small ones. */
export const MOSAIC_MAX = 5;

/** The pictures a mosaic shows, and how many wait behind "Show all". */
export function mosaic<T>(items: readonly T[]): { shown: T[]; hidden: number } {
  return { shown: items.slice(0, MOSAIC_MAX), hidden: Math.max(0, items.length - MOSAIC_MAX) };
}

/** The index after a step, wrapping around the ends: a viewer has no dead end. An empty list stays at 0. */
export function stepIndex(index: number, delta: number, count: number): number {
  if (count <= 0) return 0;
  return (((index + delta) % count) + count) % count;
}

/** "3 of 8" (a person counts from one). */
export const counter = (index: number, count: number): string => `${index + 1} of ${count}`;

/** The words for a frame that has nothing to show, said plainly: what is missing and, where it helps, why. */
export const NOTE = {
  pictureNone: "No picture yet",
  pictureFailed: "This picture could not be loaded",
  videoNone: "No video yet",
  videoFailed: "This video could not be played",
} as const;
