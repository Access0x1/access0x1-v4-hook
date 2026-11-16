// SHARING, AS A BUSINESS DOES IT: which ready-made posts a business has, what each says, the words that go with it, and the links that share it (WhatsApp, Facebook, X, Telegram), plus the
// plain links for a chat with one WhatsApp number, an email and a text message. A port of ClickReserv's lib/promo.ts (the owner, 2026-11-14: "i couldn't find the promotion page so he can post
// to social media") with the rules kept as they are there, and four kit rules added:
//
//   1. A share link is a LINK THE VISITOR PRESSES. The page never calls it: nothing here fetches, loads or embeds anything. The four hosts it goes to are listed in SHARE_HOSTS, and
//      tests/gate.test.ts lets them appear in this file and nowhere else.
//   2. Every part of a link is encoded, so a name with an ampersand, a quote or a line break arrives as typed and nothing typed can add a parameter or change the host.
//   3. A web address that is shared must be an https address with a real host, no name and password in it and no spaces (shareableLink); anything else is not shared, and says why.
//   4. A phone number for a WhatsApp chat is checked as an international number before a link is made from it (whatsappChatLink): letters, a leading zero, too few or too many digits give no link.
//
// A post is made of words the page already has, so nothing is translated twice. This file knows nothing of drawing (lib/post-layout.ts, components/kit/promote.tsx) or of any database.
// Client-safe, no clock, no randomness. tests/share.test.ts.

export const POST_KINDS = ["book", "hours", "since", "gifts"] as const;
export type PostKind = (typeof POST_KINDS)[number];

/** The two shapes a post is made in: the feed's square, and the tall story (full screen on a phone). */
export const POST_FORMATS = { square: { width: 1080, height: 1080 }, story: { width: 1080, height: 1920 } } as const;
export type PostFormat = keyof typeof POST_FORMATS;

/** What a business's posts are made from, each already in the page's language. A piece that is null is a post the business does not have. */
export type PostParts = {
  name: string;
  /** The line its trade says above its name ("Book your cut"). */
  eyebrow: string;
  /** The main action ("Book now"). */
  bookNow: string;
  /** Today's hours as a sentence ("Open today, 9:00 AM to 7:00 PM"); null when it is closed today. */
  hoursToday: string | null;
  /** How long it has been open ("20 years in business", "Since 2025"); null when it did not say. */
  story: string | null;
  /** "Gift cards"; null when it does not sell them. */
  giftCards: string | null;
  /** Its booking page, absolute. */
  link: string;
  /** Its gift card page, absolute; null when it does not sell them. */
  giftLink: string | null;
};

export type Post = {
  kind: PostKind;
  /** The big words on the picture. */
  headline: string;
  /** The smaller line under them, or null. */
  sub: string | null;
  /** The words on the button drawn on the picture. */
  cta: string;
  /** Where the post sends people: the booking page, or the gift card page. */
  link: string;
  /** What a screen reader says about the picture. */
  alt: string;
};

const clean = (s: string) => s.replace(/\s+/g, " ").trim();

/**
 * The business's posts, in the order they are offered: the one every business has, then those its facts allow. A post whose words are missing is not offered (a business closed today has
 * no "open today" post; one that never said its year has no "since" post; gift cards named with nowhere to buy one are no post either).
 */
export function postsFor(p: PostParts): Post[] {
  const name = clean(p.name);
  const make = (kind: PostKind, headline: string, sub: string | null, cta: string, link: string): Post => {
    const parts = [headline, sub, cta].filter((x): x is string => Boolean(x));
    return { kind, headline, sub, cta, link, alt: parts.join(". ") };
  };
  const out: Post[] = [make("book", name, clean(p.eyebrow) || null, clean(p.bookNow), p.link)];
  if (p.hoursToday) out.push(make("hours", clean(p.hoursToday), name, clean(p.bookNow), p.link));
  if (p.story) out.push(make("since", clean(p.story), name, clean(p.bookNow), p.link));
  if (p.giftCards && p.giftLink) out.push(make("gifts", clean(p.giftCards), name, clean(p.giftCards), p.giftLink));
  return out;
}

/** The words a post goes out with, to start from: what it says, a line break, and where to book. The owner may change every word of it. */
export function captionOf(post: Post): string {
  const said = [post.headline, post.sub].filter((x): x is string => Boolean(x)).join(" · ");
  return `${said}\n${post.cta}: ${post.link}`;
}

/** The caption with its link taken out (the sharing sites add the link themselves), however the owner edited the rest. */
export function withoutLink(caption: string, link: string): string {
  return caption.split(link).join("").replace(/[ \t]+\n/g, "\n").replace(/\n{3,}/g, "\n\n").trim();
}

/** The hosts a share link goes to. Plain links the visitor presses, never called by the page (rule 1 above); tests/gate.test.ts allows them in this file only. */
export const SHARE_HOSTS = ["wa.me", "www.facebook.com", "x.com", "t.me"] as const;

export type ShareLinks = { whatsapp: string; facebook: string; x: string; telegram: string };

/**
 * The addresses that open each site's own share window with the post's words and link filled in. Every part is encoded, so a name with an ampersand, a quote or a line break arrives as
 * typed and nothing in it can add a parameter. Instagram and TikTok have no such address: they take a picture from the phone's share sheet (components/kit/promote.tsx).
 */
export function shareLinks(caption: string, link: string): ShareLinks {
  const body = withoutLink(caption, link);
  const e = encodeURIComponent;
  return {
    whatsapp: `https://wa.me/?text=${e(`${body}\n${link}`)}`,
    facebook: `https://www.facebook.com/sharer/sharer.php?u=${e(link)}`,
    x: `https://x.com/intent/post?text=${e(body)}&url=${e(link)}`,
    telegram: `https://t.me/share/url?url=${e(link)}&text=${e(body)}`,
  };
}

/** The longest any link here may be: browsers and the apps they open differ, and 2,000 characters is what all of them take. */
export const MAX_LINK_CHARS = 2000;

/** Why a web address may not be shared, in the order the checks are made. */
export type LinkProblem = "empty" | "too-long" | "spaces" | "not-an-address" | "not-https" | "has-login" | "no-host";

/** What to tell the person for each problem, in words (rule 3 says a refusal says why). */
export const LINK_PROBLEM_WORDS: Record<LinkProblem, string> = {
  empty: "Type or paste the whole address.",
  "too-long": `That address is longer than ${MAX_LINK_CHARS} characters, which is more than the apps that open it take.`,
  spaces: "It has a space or a line break in it.",
  "not-an-address": "That is not a whole address. It starts with https://, for example https://yourbusiness.example/book.",
  "not-https": "Only https addresses are shared: a plain http one, or anything that is not a web page, is not.",
  "has-login": "It has a name and a password in it, which would go to everyone who gets the link.",
  "no-host": "The address has no real website name in it, a name with a dot like example.com.",
};

/** The reason a web address may not be shared, or null when it may. Rule 3: https only, a host with a dot, no name and password, no spaces or control characters, at most MAX_LINK_CHARS. */
export function linkProblem(raw: string): LinkProblem | null {
  const text = raw.trim();
  if (text.length === 0) return "empty";
  if (text.length > MAX_LINK_CHARS) return "too-long";
  if (/[\s\u0000-\u001f\u007f]/.test(text)) return "spaces";
  let url: URL;
  try {
    url = new URL(text);
  } catch {
    return "not-an-address";
  }
  if (url.protocol !== "https:") return "not-https";
  if (url.username !== "" || url.password !== "") return "has-login";
  if (!url.hostname.includes(".") || url.hostname.startsWith(".") || url.hostname.endsWith(".")) return "no-host";
  return null;
}

/**
 * A web address a person may share, as the address to share, or null (linkProblem says why). An address typed without a scheme is not guessed at: the person is asked for the whole address.
 */
export function shareableLink(raw: string): string | null {
  return linkProblem(raw) === null ? new URL(raw.trim()).toString() : null;
}

/** The digits of an international phone number from what a person typed ("+1 (555) 010-0123"), or null: 7 to 15 digits, the first not a zero, nothing but digits, spaces, dots, dashes, brackets and one leading plus. */
export function internationalDigits(raw: string): string | null {
  const text = raw.trim();
  if (!/^\+?[\d\s().-]+$/.test(text)) return null;
  const digits = text.replace(/\D/g, "");
  return digits.length >= 7 && digits.length <= 15 && digits[0] !== "0" ? digits : null;
}

/** A chat with one WhatsApp number, with a first message ready to send (wa.me/<digits>?text=): Colmado-style ordering by message. Null when the number is not an international number or the link would be too long. */
export function whatsappChatLink(phone: string, text = ""): string | null {
  const digits = internationalDigits(phone);
  if (!digits) return null;
  const href = text ? `https://wa.me/${digits}?text=${encodeURIComponent(text)}` : `https://wa.me/${digits}`;
  return href.length <= MAX_LINK_CHARS ? href : null;
}

/** A call to one number (tel:+<digits>), or null when it is not an international number: a phone cannot dial what is not one, so no link is made. */
export function telLink(phone: string): string | null {
  const digits = internationalDigits(phone);
  return digits ? `tel:+${digits}` : null;
}

/** An email to write: the subject and the body encoded, the address optional (the person picks one). */
export function emailLink(subject: string, body: string, to = ""): string {
  return `mailto:${encodeURIComponent(to)}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}`;
}

/** A text message to write: the body encoded, the number optional. `?&body=` is the form both iPhone and Android open. */
export function smsLink(body: string, to = ""): string {
  const digits = to ? internationalDigits(to) : "";
  return `sms:${digits ? `+${digits}` : ""}?&body=${encodeURIComponent(body)}`;
}

// ---- the words of the share bar (components/kit/share.tsx), in English and Spanish. Another language reads the English until it is translated; the names of the sites are the sites' own.

const SHARE_EN = {
  share: "Share",
  whatsapp: "WhatsApp",
  sms: "Text message",
  email: "Email",
  copyLink: "Copy link",
  copied: "Copied",
  copyFailed: "Select and copy it by hand",
  more: "More ways to share",
  facebook: "Facebook",
  x: "X",
  telegram: "Telegram",
  opensWhatsapp: " (opens WhatsApp in a new tab)",
  opensNewTab: " (opens in a new tab)",
  note: "These open the site's own share window in a new tab, with the words and the link filled in. This page sends nothing to them.",
};
const SHARE_ES: typeof SHARE_EN = {
  share: "Compartir",
  whatsapp: "WhatsApp",
  sms: "Mensaje de texto",
  email: "Correo",
  copyLink: "Copiar enlace",
  copied: "Copiado",
  copyFailed: "Selecciónalo y cópialo a mano",
  more: "Más formas de compartir",
  facebook: "Facebook",
  x: "X",
  telegram: "Telegram",
  opensWhatsapp: " (abre WhatsApp en una pestaña nueva)",
  opensNewTab: " (se abre en una pestaña nueva)",
  note: "Estos abren la ventana de compartir de cada sitio en una pestaña nueva, con el texto y el enlace ya puestos. Esta página no les envía nada.",
};
export type ShareWords = typeof SHARE_EN;
export const SHARE_WORDS_EN: ShareWords = SHARE_EN;
export const SHARE_WORDS_ES: ShareWords = SHARE_ES;
/** The share bar's words in a language: Spanish, else English. */
export const shareWords = (locale: string): ShareWords => (locale === "es" ? SHARE_ES : SHARE_EN);

/** The file a post is saved as. */
export const postFileName = (slug: string, kind: PostKind, format: PostFormat) => `${slug}-${kind}-${format}.png`;

/** The one or two letters on a post's round plate when there is no logo: the first letter of the first word and of the last, upper case ("Fade and Blade" is FB, "Northside" is N). Works on any script a letter is a character of. */
export function initialsOf(name: string): string {
  const words = clean(name).split(" ").filter(Boolean);
  const first = [...(words[0] ?? "")][0] ?? "";
  const last = words.length > 1 ? ([...(words[words.length - 1] ?? "")][0] ?? "") : "";
  return (first + last).toUpperCase();
}

/** The colours a post is drawn in: the page's, read from the look the visitor chose (components/kit/promote.tsx reads the tokens), never typed here. Text on `bg` needs 4.5:1, text on `accent` too. */
export type PostTheme = { bg: string; ink: string; muted: string; accent: string; onAccent: string; qrDark: string; qrLight: string };
