// THE FEATURES, each a part of the kit that an app uses on its own: a picture, a video, a calendar, a delivery, a receipt. Each has a page of
// its own under /features/<slug> that shows it in every state (empty, loading, full, wrong), so a person can see what they would be getting,
// and each is built only from the tokens in app/globals.css, so it takes on whichever look the visitor chose.
//
// A group is a chunk of at most five (Miller). A feature is listed here only when it is built: this list is not a promise.

import type { IconName } from "./design";

export const FEATURE_GROUPS = [
  { id: "media", title: "Pictures and video" },
  { id: "time", title: "Time and orders" },
  { id: "money", title: "Money and data" },
  { id: "markets", title: "Markets" },
  { id: "people", title: "People and shopping" },
  { id: "grow", title: "Growing a business" },
  { id: "inputs", title: "Fields and controls" },
  { id: "flow", title: "Moving around" },
  { id: "feedback", title: "Telling people things" },
] as const;
export type FeatureGroupId = (typeof FEATURE_GROUPS)[number]["id"];

export type Feature = { slug: string; title: string; group: FeatureGroupId; summary: string; icon: IconName };

/** Each slice of the kit adds its entries here and its demo in components/kit/demos.tsx (a test holds the two lists together). */
export const FEATURES: readonly Feature[] = [
  { slug: "picture", title: "Picture", group: "media", icon: "image", summary: "A picture that keeps its shape before it arrives, says so when it cannot be shown, and is always described in words." },
  { slug: "gallery", title: "Gallery", group: "media", icon: "image", summary: "One large picture and four small, never more than five at once, and a viewer for the rest with arrow keys and Escape." },
  { slug: "video", title: "Video", group: "media", icon: "video", summary: "A player that never starts by itself, fetches nothing until it is played, has a place for captions, and loads no one else's script." },
  { slug: "upload", title: "Upload", group: "media", icon: "download", summary: "A place to drop pictures: each is checked as it arrives, shown from the browser's own memory, and needs a few words about what is in it before it can be published." },
  { slug: "qr", title: "QR code", group: "media", icon: "qr", summary: "A code a phone can read, drawn from the text with nothing fetched: the words it holds are printed under it, the repair level is said, and a text that does not fit is refused with the reason, never cut." },
  { slug: "calendar", title: "Calendar", group: "time", icon: "calendar", summary: "A month a keyboard can use, every day named in words and marked by a shape, with the times of a day in groups of five, and a booking in three moves." },
  { slug: "hours", title: "Hours", group: "time", icon: "clock", summary: "The week's opening hours as seven rows, and the calendar they make, changing in the same instant. A row that does not make sense says so in words." },
  { slug: "deliveries", title: "Deliveries", group: "time", icon: "truck", summary: "Four steps with a word on each, the arrival time, the address and the courier, a picture as proof, a problem that stops the line, and the merchant's board." },
  { slug: "orders", title: "Orders", group: "time", icon: "box", summary: "A board with a column for each stage, the order you chose beside it with its one next step, and the button that moves it on and answers in four poses." },
  { slug: "receipt", title: "Receipt", group: "money", icon: "receipt", summary: "A payment as the chain says it: who paid, what the router kept, what the merchant received. Download, share and print, and honest words when it is not a payment." },
  { slug: "stat", title: "Key numbers", group: "money", icon: "chart", summary: "A number in large type, how it compares with before in an arrow and in words, a line of the last days, and where it came from. Never colour alone." },
  { slug: "chart", title: "Chart", group: "money", icon: "chart", summary: "A line you can read with a pointer or the arrow keys, an axis in round numbers, a sentence that says what it shows, and every number in a table behind it." },
  { slug: "table", title: "Table", group: "money", icon: "table", summary: "Columns you can sort, five rows a page and never more, a row you can choose, and a table that becomes cards on a phone without losing its meaning." },
  { slug: "price", title: "Price", group: "money", icon: "coin", summary: "A price from an oracle with how old it is and who said it: fresh, late with its number kept, or unreadable with the reason and no number." },
  { slug: "swap", title: "Other tokens", group: "markets", icon: "coin", summary: "What paying in another token would cost, from Uniswap's pools and checked against Chainlink: every pool said in words, a pool that disagrees is not used, and it is a price, never a payment." },
  { slug: "venue", title: "Venue", group: "markets", icon: "shield", summary: "A pool that only approved wallets can trade, as its contracts describe it: what it charges, who may trade, whether it is halted, what its limits are, and whether this wallet is approved." },
  { slug: "identity", title: "Identity", group: "people", icon: "user", summary: "A person as a name service draws them: a picture made from the address, the name, the short address with Copy, and a profile with their records printed as text." },
  { slug: "shop", title: "Shop", group: "people", icon: "store", summary: "Products with a quantity on each, and the cart beside them line by line, in whole cents, with Pay as the one way forward." },
  { slug: "plans", title: "Plans", group: "people", icon: "tag", summary: "Three plans at the most, the recommended one marked in words, and a switch between monthly and yearly that says exactly what a year saves." },
  { slug: "share", title: "Share", group: "grow", icon: "share", summary: "Send a link by WhatsApp, a text message, an email or the phone's own share sheet, with Facebook, X and Telegram one press further in. A chat with one number, a message ready in it, and an address checked before it is shared." },
  { slug: "promote", title: "Promote", group: "grow", icon: "image", summary: "Ready-made posts a business shares, drawn in the visitor's own browser in the colours of their look, square for the feed or tall for stories, with the address and a QR code on them, and the words to send with each." },
  { slug: "refer", title: "Refer", group: "grow", icon: "star", summary: "Bring another business, get a month free: the owner's own link, where each business they brought stands in words and dots, and the page the person they send it to lands on. A month is earned when the business has paid." },
  { slug: "join", title: "Join by QR", group: "grow", icon: "qr", summary: "The page a walk-in lands on after scanning a business's join code: who it is, what the business will receive, one button, and every state from signed out to joined, with the mark the owner's list wears." },
  { slug: "chat", title: "Chat", group: "people", icon: "user", summary: "A conversation panel: messages read in a well, one box to write in, a message that fails says so and can be tried again, long words and right-to-left names kept inside the panel." },
  { slug: "notifications", title: "Notifications bell", group: "people", icon: "bell", summary: "A bell with the number of new notes, the new ones first, mark read, follow, mark all read, in every state: none, 120, hostile text, one note twice." },
  { slug: "accent", title: "Your colour", group: "inputs", icon: "sliders", summary: "A business picks one colour and the page wears it where it can be read: it is measured against every look, light and dark, and a deeper or lighter tone of the same hue stands in where it cannot be read, said in words with the number." },
  { slug: "fields", title: "Fields", group: "inputs", icon: "form", summary: "Boxes with the label above and a hint that keeps its line, a list, switches that are said three ways, one choice among three, and a quantity." },
  { slug: "tabs", title: "Tabs", group: "flow", icon: "panel", summary: "One place in the tab order for the whole row, the arrow keys between the tabs, and one panel at a time, with five tabs at the most." },
  { slug: "steps", title: "Steps", group: "flow", icon: "steps", summary: "Where you are in a few steps, in words and in a picture: the ones before are checked, the current one is marked, and at most five." },
  { slug: "menu", title: "Menu", group: "flow", icon: "more", summary: "A few actions on one thing, on the browser's own popover: it closes on Escape and on a press outside, and the arrow keys move between the items." },
  { slug: "banner", title: "Banner", group: "feedback", icon: "info", summary: "A notice in the place it is about, with a mark for each of four tones, announced at once when it is a problem and politely when it is not." },
  { slug: "toast", title: "Toast", group: "feedback", icon: "bell", summary: "A result the person did not wait on, in a corner: long enough to read twice, held while the pointer is on it, and never more than three at once." },
  { slug: "dialog", title: "Dialog", group: "feedback", icon: "panel", summary: "A question on the browser's own dialog, or the details of one thing in a drawer: the page behind cannot be reached, and Escape always closes it." },
];

export const featureBySlug = (slug: string): Feature | undefined => FEATURES.find((f) => f.slug === slug);
export const featuresIn = (group: FeatureGroupId): Feature[] => FEATURES.filter((f) => f.group === group);
