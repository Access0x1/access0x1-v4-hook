// ONE STOP FOR THE KEYBOARD, MANY CHOICES INSIDE IT: tabs and menus put the whole list at one place in the tab order and move between the items with the arrow
// keys (so a person never tabs through ten tabs to get past them). The same few rules serve both, so they are one function: the keys that apply move to the
// next or the previous item and wrap round the ends, Home and End go to the ends, and any other key is not ours (null: let it through).

export type Axis = "x" | "y";

/** The index a key moves to, or null when the key is not one of the keys for this axis. An empty list stays at 0. */
export function moveIndex(index: number, key: string, count: number, axis: Axis = "x"): number | null {
  if (count <= 0) return key === "Home" || key === "End" || key === (axis === "x" ? "ArrowRight" : "ArrowDown") || key === (axis === "x" ? "ArrowLeft" : "ArrowUp") ? 0 : null;
  const next = axis === "x" ? "ArrowRight" : "ArrowDown";
  const previous = axis === "x" ? "ArrowLeft" : "ArrowUp";
  if (key === next) return (index + 1) % count;
  if (key === previous) return (index - 1 + count) % count;
  if (key === "Home") return 0;
  if (key === "End") return count - 1;
  return null;
}
