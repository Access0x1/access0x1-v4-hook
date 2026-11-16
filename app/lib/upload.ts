// UPLOADING PICTURES, AS PURE FUNCTIONS: which files a page takes, how big, how many, and when a picture is described well enough to publish. The part that
// shows it (components/kit/media.tsx) only draws what these decide.
//
//   - Four picture types are taken (JPEG, PNG, WebP, AVIF). SVG is refused on purpose: it is a document that can carry a script.
//   - At most five megabytes a picture and twelve at a time: a limit a person can understand, said in words when it stops them.
//   - Every picture is described before it can be published (CROPS and accessibility agree): the description is for the person who cannot see it,
//     so a filename is not one, and a few letters are not one.

export const ACCEPT_TYPES = ["image/jpeg", "image/png", "image/webp", "image/avif"] as const;
export const MAX_BYTES = 5 * 1024 * 1024;
export const MAX_FILES = 12;
export const MIN_DESCRIPTION = 8;

export type FileCheck = { ok: true } | { ok: false; reason: string };

/** "820 KB", "4.2 MB": sizes a person reads (1 KB is 1,024 bytes). */
export function sizeWords(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(Math.round((bytes / (1024 * 1024)) * 10) / 10).toString()} MB`;
}

/** Is this file one the page takes, and is there room for it? `already` is how many pictures are in the list. */
export function checkFile(file: { name: string; type: string; size: number }, already: number): FileCheck {
  if (already >= MAX_FILES) return { ok: false, reason: `At most ${MAX_FILES} pictures at a time.` };
  if (!(ACCEPT_TYPES as readonly string[]).includes(file.type)) return { ok: false, reason: `${file.name} is not a picture this page takes (JPEG, PNG, WebP or AVIF).` };
  if (file.size === 0) return { ok: false, reason: `${file.name} is empty.` };
  if (file.size > MAX_BYTES) return { ok: false, reason: `${file.name} is ${sizeWords(file.size)}; the most is ${sizeWords(MAX_BYTES)}.` };
  return { ok: true };
}

const stem = (name: string): string => name.replace(/\.[^.]+$/, "").toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();

/** Is this a description for someone who cannot see the picture: at least a few words' worth, and not just the file's name. */
export function describes(alt: string, filename: string): boolean {
  const text = alt.trim();
  if (text.length < MIN_DESCRIPTION) return false;
  return text.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim() !== stem(filename);
}

/** How many pictures still need a description, and so whether the set can be published. */
export function readiness(items: readonly { alt: string; name: string }[]): { ready: boolean; missing: number } {
  const missing = items.filter((i) => !describes(i.alt, i.name)).length;
  return { ready: items.length > 0 && missing === 0, missing };
}
