// WHO SOMEONE IS, AS A PERSON READS IT: a name when there is one, and the shortened address when there is not. An account is always its address
// (a name is a label someone chose, and is shown beside the address, never instead of knowing it); and a person with no picture still gets one,
// drawn from their address, so the same address looks the same on every page and in every look.

/** "0x7099…79C8" for a long address; anything else (a name, an order id) is returned as it is. */
export const shortAddress = (value: string): string => (/^0x[0-9a-fA-F]{12,}$/.test(value) ? `${value.slice(0, 6)}…${value.slice(-4)}` : value);

/** True for 0x and forty hexadecimal digits. */
export const isAddress = (value: string): boolean => /^0x[0-9a-fA-F]{40}$/.test(value);

/** A 32-bit fingerprint of the whole address (FNV-1a), so every digit of it, the last ones too, changes the picture. */
function fingerprint(text: string): number {
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 0x01000193);
  }
  return h >>> 0;
}

/** The two hues (0 to 359) and the turn (0 to 359) of a generated picture, taken from the whole address, so it never changes and addresses that begin alike still differ. */
export function avatarSeed(address: string): { a: number; b: number; turn: number } {
  const x = fingerprint(address.toLowerCase());
  const y = Math.imul(x ^ (x >>> 15), 0x2c1b3c6d) >>> 0;
  const z = Math.imul(y ^ (y >>> 12), 0x297a2d39) >>> 0;
  return { a: x % 360, b: ((y % 360) + 90) % 360, turn: z % 360 };
}

/** The CSS for that picture: a soft two-colour blend at an angle, the way an address with no picture is usually drawn. */
export function avatarBackground(address: string): string {
  const { a, b, turn } = avatarSeed(address);
  return `linear-gradient(${turn}deg, hsl(${a} 72% 56%), hsl(${b} 78% 62%))`;
}

/** What a name looks like in a profile: lowercase, with no spaces, as a name system writes it. */
export const cleanName = (value: string): string => value.trim().toLowerCase().replace(/\s+/g, "");

export type Profile = {
  address: string;
  name?: string | null;
  about?: string | null;
  /** Records a person chose to publish: a web address, an email, a handle. They are shown as given and never followed by the page itself. */
  records?: { website?: string; email?: string; x?: string; github?: string };
};
