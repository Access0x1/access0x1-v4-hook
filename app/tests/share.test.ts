import { describe, expect, it } from "vitest";
import {
  LINK_PROBLEM_WORDS,
  MAX_LINK_CHARS,
  POST_FORMATS,
  POST_KINDS,
  SHARE_HOSTS,
  SHARE_WORDS_EN,
  SHARE_WORDS_ES,
  captionOf,
  emailLink,
  initialsOf,
  internationalDigits,
  linkProblem,
  postFileName,
  postsFor,
  shareLinks,
  shareWords,
  shareableLink,
  smsLink,
  whatsappChatLink,
  withoutLink,
  type PostParts,
  type ShareWords,
} from "../lib/share";

// The posts a business shares (a port of ClickReserv's promo tests, with the rules kept) and the plain links the kit adds: a WhatsApp chat with one number, an email, a text message, and the
// check that decides which web address may be shared at all.

const parts = (over: Partial<PostParts> = {}): PostParts => ({
  name: "Northside Barbers",
  eyebrow: "Reserva en línea",
  bookNow: "Reserva tu silla",
  hoursToday: "Abierto hoy, de 9:00 a 19:00",
  story: "20 años en el negocio",
  giftCards: "Tarjetas de regalo",
  link: "https://northside.example/book",
  giftLink: "https://northside.example/book/gift-card",
  ...over,
});

describe("the posts a business has", () => {
  it("a business with everything has the four, in order, each sending people to its own page", () => {
    const posts = postsFor(parts());
    expect(posts.map((p) => p.kind)).toEqual([...POST_KINDS]);
    expect(posts.map((p) => p.headline)).toEqual(["Northside Barbers", "Abierto hoy, de 9:00 a 19:00", "20 años en el negocio", "Tarjetas de regalo"]);
    expect(posts.map((p) => p.link)).toEqual(["https://northside.example/book", "https://northside.example/book", "https://northside.example/book", "https://northside.example/book/gift-card"]);
    // The first leads with its trade's line; the rest put the business's name under their own headline.
    expect(posts[0]).toMatchObject({ sub: "Reserva en línea", cta: "Reserva tu silla" });
    expect(posts[1]).toMatchObject({ sub: "Northside Barbers", cta: "Reserva tu silla" });
    expect(posts[3]).toMatchObject({ sub: "Northside Barbers", cta: "Tarjetas de regalo" });
  });

  it("a post whose words are missing is not offered: closed today, no year said, no gift cards", () => {
    expect(postsFor(parts({ hoursToday: null })).map((p) => p.kind)).toEqual(["book", "since", "gifts"]);
    expect(postsFor(parts({ story: null })).map((p) => p.kind)).toEqual(["book", "hours", "gifts"]);
    expect(postsFor(parts({ giftCards: null })).map((p) => p.kind)).toEqual(["book", "hours", "since"]);
    // CONTROL: gift cards named but nowhere to buy one is no post either.
    expect(postsFor(parts({ giftLink: null })).map((p) => p.kind)).toEqual(["book", "hours", "since"]);
    expect(postsFor(parts({ hoursToday: null, story: null, giftCards: null, giftLink: null })).map((p) => p.kind)).toEqual(["book"]);
  });

  it("every business has the first post, with spaces tidied, and a picture description a screen reader can read", () => {
    const [book] = postsFor(parts({ name: "  Fade \n  and   Blade ", eyebrow: " ", bookNow: " Book now " }));
    expect(book?.headline).toBe("Fade and Blade");
    expect(book?.sub).toBeNull();
    expect(book?.cta).toBe("Book now");
    expect(book?.alt).toBe("Fade and Blade. Book now");
  });
});

describe("the words a post goes out with", () => {
  it("start from what the picture says and where to book; the owner may change every word", () => {
    const [book, hours] = postsFor(parts());
    expect(captionOf(book!)).toBe("Northside Barbers · Reserva en línea\nReserva tu silla: https://northside.example/book");
    expect(captionOf(hours!)).toBe("Abierto hoy, de 9:00 a 19:00 · Northside Barbers\nReserva tu silla: https://northside.example/book");
  });

  it("the link is taken out wherever the owner left it, and nothing else is lost", () => {
    const link = "https://northside.example/book/x";
    expect(withoutLink(`Fresh cuts today\nBook: ${link}`, link)).toBe("Fresh cuts today\nBook:");
    expect(withoutLink(`${link}\n\n\n\nFresh cuts`, link)).toBe("Fresh cuts");
    expect(withoutLink("No link in these words", link)).toBe("No link in these words");
    expect(withoutLink(`${link} ${link}`, link)).toBe("");
  });
});

describe("the links that share a post", () => {
  const link = "https://northside.example/book";
  const caption = `Fade & Co: 50% off "this week" <b>#1</b>\nBook: ${link}`;
  const decoded = (href: string, param: string) => new URL(href).searchParams.get(param);

  it("open each site's share window with the words and the link filled in, every part encoded so nothing typed can add a parameter", () => {
    const links = shareLinks(caption, link);
    const body = 'Fade & Co: 50% off "this week" <b>#1</b>\nBook:';
    expect(decoded(links.x, "text")).toBe(body);
    expect(decoded(links.x, "url")).toBe(link);
    expect([...new URL(links.x).searchParams.keys()]).toEqual(["text", "url"]);
    expect(decoded(links.telegram, "text")).toBe(body);
    expect(decoded(links.telegram, "url")).toBe(link);
    expect(decoded(links.facebook, "u")).toBe(link);
    expect([...new URL(links.facebook).searchParams.keys()]).toEqual(["u"]);
    expect(decoded(links.whatsapp, "text")).toBe(`${body}\n${link}`);
    expect([...new URL(links.whatsapp).searchParams.keys()]).toEqual(["text"]);
    for (const href of Object.values(links)) expect(href.startsWith("https://"), href).toBe(true);
  });

  it("keep a link that has a query and a fragment of its own whole: what follows its ampersand is not taken for another parameter, and its # does not end the share link", () => {
    const tricky = "https://northside.example/book?from=ana&x=1#top";
    const links = shareLinks(`Book: ${tricky}`, tricky);
    expect(decoded(links.facebook, "u")).toBe(tricky);
    expect(decoded(links.x, "url")).toBe(tricky);
    expect(decoded(links.telegram, "url")).toBe(tricky);
    expect(decoded(links.whatsapp, "text")).toBe(`Book:\n${tricky}`);
    expect([...new URL(links.facebook).searchParams.keys()]).toEqual(["u"]);
    expect([...new URL(links.x).searchParams.keys()]).toEqual(["text", "url"]);
    expect([...new URL(links.telegram).searchParams.keys()]).toEqual(["url", "text"]);
    for (const href of Object.values(links)) expect(new URL(href).hash, href).toBe("");
  });

  it("go to the sites' own hosts, whatever the words say, and those are exactly the four the gate lists", () => {
    const hosts = Object.values(shareLinks("https://evil.example/ & more", link)).map((h) => new URL(h).host);
    expect(hosts).toEqual(["wa.me", "www.facebook.com", "x.com", "t.me"]);
    expect([...SHARE_HOSTS]).toEqual(hosts);
  });
});

describe("a web address that may be shared", () => {
  it("is an https address with a real host, written out in full", () => {
    expect(shareableLink("https://northside.example/book")).toBe("https://northside.example/book");
    expect(shareableLink("  https://northside.example/book?from=ana  ")).toBe("https://northside.example/book?from=ana");
  });

  it("is refused when it is not: no scheme, http, another scheme, a name and password, no dot in the host, spaces, nothing", () => {
    for (const bad of ["", "   ", "northside.example/book", "http://northside.example", "javascript:alert(1)", "data:text/html,x", "ftp://northside.example", "https://user:pw@northside.example", "https://localhost/x", "https://north side.example", "https://.example", "https://northside.example./x", "https://northside.example/a\nb"]) {
      expect(shareableLink(bad), JSON.stringify(bad)).toBeNull();
    }
  });

  it("is refused when it is too long to open", () => {
    const base = "https://northside.example/";
    expect(shareableLink(base + "a".repeat(MAX_LINK_CHARS - base.length))).not.toBeNull();
    expect(shareableLink(base + "a".repeat(MAX_LINK_CHARS - base.length + 1))).toBeNull();
  });

  it("says why it is refused, one reason for each way an address can be wrong, and agrees with shareableLink on every one", () => {
    const cases: [string, ReturnType<typeof linkProblem>][] = [
      ["", "empty"],
      ["   ", "empty"],
      ["https://northside.example/" + "a".repeat(MAX_LINK_CHARS), "too-long"],
      ["https://north side.example", "spaces"],
      ["https://northside.example/a\nb", "spaces"],
      ["northside.example/book", "not-an-address"],
      ["http://northside.example", "not-https"],
      ["javascript:alert(1)", "not-https"],
      ["data:text/html,x", "not-https"],
      ["ftp://northside.example", "not-https"],
      ["https://user:pw@northside.example", "has-login"],
      ["https://localhost/x", "no-host"],
      ["https://northside.example./x", "no-host"],
      ["https://northside.example/book", null],
      ["  https://northside.example/book?from=ana  ", null],
    ];
    for (const [raw, reason] of cases) {
      expect(linkProblem(raw), JSON.stringify(raw)).toBe(reason);
      expect(shareableLink(raw) === null, JSON.stringify(raw)).toBe(reason !== null);
    }
    // every reason has words, and none of them is empty or names a thing the person did not do
    for (const problem of Object.keys(LINK_PROBLEM_WORDS) as NonNullable<ReturnType<typeof linkProblem>>[]) expect(LINK_PROBLEM_WORDS[problem].length, problem).toBeGreaterThan(20);
    expect(Object.keys(LINK_PROBLEM_WORDS).sort()).toEqual(["empty", "has-login", "no-host", "not-an-address", "not-https", "spaces", "too-long"]);
  });
});

describe("a phone number for a WhatsApp chat", () => {
  it("is an international number: the digits are taken from what was typed, the plus and the punctuation left out", () => {
    expect(internationalDigits("+1 (555) 010-0123")).toBe("15550100123");
    expect(internationalDigits("1.555.010.0123")).toBe("15550100123");
    expect(internationalDigits("  +44 20 7946 0958 ")).toBe("442079460958");
  });

  it("is refused when it is not one: letters, a leading zero, too few digits, too many, a plus in the middle", () => {
    for (const bad of ["", "call me", "0155501001", "+0 555 010 0123", "123456", "1234567890123456", "555+010+0123", "+1 555 010 0123 ext 4"]) {
      expect(internationalDigits(bad), JSON.stringify(bad)).toBeNull();
    }
    expect(internationalDigits("1234567")).toBe("1234567");
    expect(internationalDigits("123456789012345")).toBe("123456789012345");
  });

  it("makes a chat link with the first message encoded, or with none", () => {
    expect(whatsappChatLink("+1 555 010 0123")).toBe("https://wa.me/15550100123");
    expect(whatsappChatLink("+1 555 010 0123", "Hi, 2 lb of rice & a 6-pack?")).toBe("https://wa.me/15550100123?text=Hi%2C%202%20lb%20of%20rice%20%26%20a%206-pack%3F");
    const withText = whatsappChatLink("+1 555 010 0123", "a & b=c\nd");
    expect(new URL(withText!).searchParams.get("text")).toBe("a & b=c\nd");
    expect([...new URL(withText!).searchParams.keys()]).toEqual(["text"]);
  });

  it("makes no link from a number that is not one, or for a message too long to open", () => {
    expect(whatsappChatLink("not a number", "Hi")).toBeNull();
    expect(whatsappChatLink("+1 555 010 0123", "x".repeat(MAX_LINK_CHARS))).toBeNull();
  });
});

describe("an email and a text message", () => {
  it("encode every part, so a subject or a body cannot add a header or a recipient", () => {
    const mail = emailLink("Try this & that", "Line one\nLine two, a=b&c=d");
    expect(mail.startsWith("mailto:?subject=")).toBe(true);
    const url = new URL(mail);
    expect(url.protocol).toBe("mailto:");
    expect(url.searchParams.get("subject")).toBe("Try this & that");
    expect(url.searchParams.get("body")).toBe("Line one\nLine two, a=b&c=d");
    expect([...url.searchParams.keys()]).toEqual(["subject", "body"]);
    expect(emailLink("s", "b", "ana@northside.example")).toBe("mailto:ana%40northside.example?subject=s&body=b");
  });

  it("opens a text message with the words filled in, on the form both iPhone and Android take, and a number only when it is a real one", () => {
    expect(smsLink("Book here: https://northside.example/book")).toBe("sms:?&body=Book%20here%3A%20https%3A%2F%2Fnorthside.example%2Fbook");
    expect(smsLink("Hi", "+1 555 010 0123")).toBe("sms:+15550100123?&body=Hi");
    expect(smsLink("Hi", "nonsense")).toBe("sms:?&body=Hi");
  });
});

describe("the shapes and the file", () => {
  it("a square for the feed and a tall one for stories, and a file named for the business, the post and the shape", () => {
    expect(POST_FORMATS.square).toEqual({ width: 1080, height: 1080 });
    expect(POST_FORMATS.story).toEqual({ width: 1080, height: 1920 });
    expect(postFileName("northside", "hours", "story")).toBe("northside-hours-story.png");
  });

  it("the round plate has the first letter of the first word and of the last, upper case, in any script", () => {
    expect(initialsOf("Fade and Blade")).toBe("FB");
    expect(initialsOf("Northside")).toBe("N");
    expect(initialsOf("  northside   barbers  ")).toBe("NB");
    expect(initialsOf("École de coiffure")).toBe("ÉC");
    // the first letter of the first word and of the LAST word (the last word's first letter, not its last)
    expect(initialsOf("北街 理发店")).toBe("北理");
    expect(initialsOf("")).toBe("");
    expect(initialsOf("😀 smile")).toBe("😀S");
  });
});

describe("the words of the share bar", () => {
  it("English and Spanish have the same keys, Spanish says each in Spanish (the sites' own names stay), and any other language reads the English", () => {
    expect(Object.keys(SHARE_WORDS_ES)).toEqual(Object.keys(SHARE_WORDS_EN));
    const same = (Object.keys(SHARE_WORDS_EN) as (keyof ShareWords)[]).filter((k) => SHARE_WORDS_ES[k] === SHARE_WORDS_EN[k]);
    expect(same.sort()).toEqual(["facebook", "telegram", "whatsapp", "x"]);
    expect(shareWords("es")).toBe(SHARE_WORDS_ES);
    expect(shareWords("en")).toBe(SHARE_WORDS_EN);
    expect(shareWords("fr")).toBe(SHARE_WORDS_EN);
    for (const words of [SHARE_WORDS_EN, SHARE_WORDS_ES]) for (const [key, value] of Object.entries(words)) expect(value.length, key).toBeGreaterThan(0);
  });
});
