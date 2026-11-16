# GitHat `immutable` template

> **DRAFT. NOT RELEASED.** This template is not listed anywhere: it is not in `create-githat`, not on the starters page, has no public
> repository and is not on npm. `package.json` says `"private": true`, so `npm publish` refuses it. What has to happen before it is
> released is in [RELEASE-HOLD.md](RELEASE-HOLD.md).

Pages that use the **Access0x1 kit three ways** (from code, through APIs, through the person's own wallet), with its code **pinned and
checkable**: one hash names every file of a release, and a signed review list can say "revoked" the moment a release is abused.

| Area | Pages | What it is |
|---|---|---|
| **Customer** | `/` Pay, `/book`, `/track`, `/shop`, `/receipt` | what a person paying, booking or ordering sees. Pay is set out as a swap card is (you pay, an arrow, what the merchant receives, one line of rate that opens into how each number is worked out and the exact calls, then the one button); Receipt as a confirmation is (a mark, the amount, five rows, then download, share, print); a day and a time, an order and where it is, a cart |
| **Merchant** | `/merchant` Overview and four hubs. A hub is one page in the sidebar that holds its own pages as tabs under the title (the sidebar is capped at seven pages and a tab is not one of them): **Desk** (`/merchant/desk/calendar`, `/merchant/desk/orders`), **Catalog** (`/merchant/catalog/media`), **Money** (`/merchant/money/sales`, `/merchant/money/payouts`), **Settings** (`/merchant/settings/connections`) | a dashboard: a sidebar of what a business does (Run, Earn, Set up), key numbers with how each compares, a chart, tables of five rows a page, and side panels that are always about right now or the one thing chosen. Payouts is where a merchant registers, reads what the router holds and claims it; sign in with Ethereum is optional |
| **Features** | `/features` and one page for each of 23 parts, `/features/<name>` | every part alone and in every state (picture, gallery, video, upload, calendar, hours, deliveries, orders, receipt, key numbers, chart, table, price, identity, shop, plans, fields, tabs, steps, menu, banner, toast, dialog), built from the same tokens as the pages |
| `/api` **API** | the pay-per-call route (x402) and the card route (through SebasTN) | API |
| `/verify` **Verify** | this copy against its pinned release, the kit record against the chain, the review status | |
| `/claim` **Claim** | one static HTML file: the merchant takes what it is owed from its own wallet, with no server (needed where the router keeps receipts in lanes: the test router does; the live routers push the money out in the payment, see below) | wallet |

## Kit pages: one look, three families

Every page and every part is drawn only from the tokens in `app/globals.css` (colours, corners, 48 px targets, one block of motion), so all of it takes on whichever of the
six looks the visitor chose, light or dark. Parts take their data by props. The kit's own sample content is in `lib/sample.ts`, deterministic, with sample
transactions and payers that are visibly made up, and every page that shows it carries a **Sample data** tag: a test fails when one does not. Money is exact integers
(whole cents, or the token's units); a number is rounded only to be shown.

**The sponsors are seams, and each says what it is.** `/merchant/settings/connections` says **live**, **late**, **ready** or **in your app** for each, and runs a real check for the ones that can be checked. ("In your app" is for a sponsor whose part runs in the app that is built from this kit, not in the kit: its page gives the reason and the way in. Nothing here pretends to be connected.)

| Sponsor | State here | What it does |
|---|---|---|
| Chainlink | live | price feeds read from the chain with how old each is (a late price keeps its number and says it is late; one that cannot be read shows the reason and no number) |
| ENS | ready when `KIT_ENS_RPC` is set | a name is shown for an address only when the reverse and the forward lookups agree and the name is normalised; the picture is drawn from the address, nothing is fetched; a profile card shows the records as text and never follows them |
| The Graph | ready when `KIT_GRAPH_URL` is set | the history on the Sales page (schema in `subgraph/`); the whole answer is refused if any row is not gross = fee + net, and each row links to its receipt on the chain. A receipt itself is always read from the chain, never from an index |
| Uniswap, prices | live when a pool agrees with Chainlink | `/features/swap`: what paying in ETH would cost, from the pools of the recorded v4 PoolManager and V4Quoter, checked against Chainlink's ETH price. **A price, never a payment**: the recorded router has no swap venue, so nothing here swaps. A pool is used only when it is within 2% of Chainlink; each pool that was asked has a line, including the ones that cannot answer; a late Chainlink price makes the answer "unchecked", never "agrees". On Base Sepolia the pools anyone left there disagree with Chainlink, and the card says so |
| Uniswap, permissioned pools | ready when `KIT_UNISWAP_RPC` and `KIT_VENUES` are set | `/features/venue`: a pool that only approved wallets can trade (Uniswap's tokenized-securities venue), described from its own contracts and read only: what it charges, who may trade, whether it can be halted, its limits, and whether a wallet you paste is approved. Uniswap's hook and factory are checked against the recorded code first; a pool is described whole or not at all; nothing says "compliant" |
| World, Privy and Dynamic, 0G, LI.FI, Yellow | in your app | the page gives the reason for each (they run where the person signs in, stores or routes, which is the app's, not a template's) |

**Where the Sales pages read payments from** is `KIT_SALES_SOURCE` or `?source=`: `sample` (the default), `chain` (the last 9,000 blocks, at most 200 rows) or `graph`. A source that fails shows why and shows no rows; it never quietly shows another source's.

## Growing a business: share, posts, a free month

Three parts for a business that wants more customers, ported from ClickReserv (its Promote page, its Billing card and its invited page) with their rules kept. Each is under
`/features/<name>`, every number in them is exact, and all of it runs in the visitor's own browser.

- **Share** (`components/kit/share.tsx`, `lib/share.ts`, `/features/share`): WhatsApp, a text message, an email, the phone's own share sheet where it has one and a link to copy, with
  Facebook, X and Telegram one press further in; a WhatsApp chat with one number with the first message ready (the way an order by message starts); and a check on which web address
  may be shared. **Each is a plain link the visitor presses**: the page never calls it, fetches nothing and loads nothing from it. The four sites a link opens (`wa.me`,
  `www.facebook.com`, `x.com`, `t.me`) are written in `lib/share.ts` and nowhere else (`tests/gate.test.ts` fails when one appears elsewhere, and when the code that shares a link
  fetches, loads an image or a frame, or opens a socket). Every part of a link is encoded, so a name with an ampersand or a line break arrives as typed and nothing typed can add a
  parameter. An address is shared only when it is a whole https address with a real website name, no name and password in it, no spaces and at most 2,000 characters, and when it is
  not the reason is said in words. A phone number is checked as an international number (7 to 15 digits, the first not a zero) before a chat link is made from it.
- **Promote** (`components/kit/promote.tsx`, `lib/post-layout.ts`, `/features/promote`): ready-made posts (the booking page, today's hours, how long it has been open, gift cards),
  square for the feed or tall for stories, **drawn on a canvas in the visitor's own browser**, with the device's own fonts (so a name in Arabic, Hindi, Thai or Chinese comes out
  right, and the address and the QR code swap sides for a language written right to left), in the colours of the look they chose (drawn again when they change it), with the address and a QR code printed on them. The picture is never sent anywhere:
  it is the preview, the file they save and what the phone's share sheet takes. Where a box of words, a long name or a story's own controls could crowd it, `lib/post-layout.ts`
  decides every size and box with no canvas in it, and its tests hold every shape to the page. Instagram and TikTok have no share address: they take the picture from the phone's share sheet.
- **Refer** (`components/kit/refer.tsx`, `lib/refer.ts`, `/features/refer`): *Bring another business, get a month free*. The rule is ClickReserv's today and every number of it is in
  `REFERRAL_TERMS`: a business's own link is `/?from=<its slug>`; the visitor has 30 days to create a business and the first link wins; when the business that came has **paid 2 months**
  of its plan, the business whose link it was earns **one month of its own plan free**, taken off its next bill, once for each business it brought and never for one of its own. A sign-up
  that never pays earns nothing, and the card says so. The kit holds the rule and the words (English and Spanish; another language reads the English); where each business stands is said in
  words and drawn as a dot for each month it needs, filled for each it has paid, never by colour alone; it keeps no count and moves no money: the app credits the month on its own bill.
  `InvitedLanding` is the page a visitor lands on after following a link (one promise, one button, nothing about days, fees or prices). This is ClickReserv's referral month, the one it gives
  today; it is not the older fee-free-days rule (closed there since 2026-10-19), nor Colmado's stores-bringing-stores, which is that same older rule and has been closed to new links since 2026-11-04.

The made-up business in the demos has addresses that end in `.example`, a name that can never be a real one, and the gate lets that ending (and only that) stand for an address.

## The three doors, one table

| Door | Where | How |
|---|---|---|
| **Code** | `lib/kit/code.ts`, `scripts/` | typed viem helpers: register, quote, pay, read, claim. Your own server or script sends the transactions |
| **API** | `lib/kit/api.ts`, `app/api/x402/hello`, `app/api/card` | x402 v2 (an agent pays USDC per request, settled only after the route answers); a card checkout link |
| **Wallet** | `lib/kit/wallet.ts`, `components/access0x1-pay.tsx` | any injected wallet (EIP-1193); the pay button is `@access0x1/react` |

**The calls table** (`lib/calls.ts`) lists the only four transactions the pages can build: `registerMerchant`, `approve`, `payToken`,
`claim`. Each goes to the contract the record names, never carries native value, and has no extra bytes. An approval goes to the router
and is for **exactly** the amount that was shown; there is no approval for all tokens. Every wallet write is checked against the table
once more at the last step, and `tests/gate.test.ts` reads the source and fails the build if any other file can send a transaction.

## Immutable, and still able to take down

- `npm run verify` prints the **tree hash**: SHA-256 over the sorted list of every file's SHA-256 (what `shasum -a 256` prints). It
  leaves out `node_modules`, build output, `extend/`, `deployment.json`, `PINNED.json` and local env files. It needs nothing installed.
- `npm run pin` writes `PINNED.json` at the freeze; after that `verify` says PASS for exactly those files and names any file that
  differs. Building changes no file of the release (`tsconfig.json` is committed in the form Next.js leaves it).
- The review list (`review.config.json`) is one JSON signed by a Safe (ERC-1271), append-only. Revoking is immediate, and a page that
  cannot read the list says "review status unknown", never "reviewed".
- A revocation changes what GitHat's list, hosting and badge say. It **cannot** touch the contracts, and it cannot stop anyone running
  the same files from their own disk, where they stay checkable by hash. The page's self-check is a convenience: a copy that was
  altered could alter it too. The proof is `npm run verify` on a clean copy.

## Run it

```bash
npm ci
cp .env.example .env.local     # everything in it is optional
npm run dev                    # http://localhost:3000
npm run check                  # types and tests
```

On a local copy of Base Sepolia (needs [Foundry](https://getfoundry.sh)): `npm run chain`, then `npm run merchant -- --local` registers a
merchant, pays it $1 and claims it. Put the printed id in `NEXT_PUBLIC_ACCESS0X1_MERCHANT`. Everything runs on **Base Sepolia, a test
network**; the record (`kit.record.json`) covers no other network.

## How it looks, and why

The pages are built to read as a product from a company that sweats details, to an investor and to a person who has never heard of the kit
alike: calm greys, one accent, system type, generous space, real depth, and motion that explains. None of it is taste left to a comment:
`tests/design.test.ts` and `tests/contrast.test.ts` read `app/globals.css` and fail the build when a rule is broken, and
`scripts/check-design.mjs` reads the pages a browser is actually sent.

**Six looks.** Each is one block of variables with a light and a dark side. A visitor's system decides the side unless they pick one in
the footer, and a visitor's choice is a cookie, so the server renders their look with the first byte and the page never flashes the wrong
one. Set the default for everyone with `KIT_THEME`; restyle by overriding the variables of one block.

| Look | Feels like | Accent | Headings |
|---|---|---|---|
| `ledger` (the default) | how an exchange speaks to a person who pays or holds, to a customer and to a business: white, one bold blue, calm greys, big plain numbers | blue | system sans, pill buttons |
| `bloom` | how a swap interface speaks: soft pink on near-black or pale blush, very round cards, a swap card in the middle | pink | system sans, round buttons |
| `studio` | a product page from a company that sweats details | blue | system sans, pill buttons |
| `midnight` | a fintech dashboard after dark | indigo | rounded, an indigo bloom of light |
| `paper` | an editorial, human page | terracotta | serif, flat faces |
| `mono` | a developer's terminal, the highest contrast | black and white | monospace, hard edges |

`ledger` and `bloom` copy **layout and proportion only**, from public design material (the open-source Coinbase Design System's space and corner scale; the arrangement of a swap
interface's card and of a pool's page): no logo, no name, no font and no image of anyone's is used, and no page says it is, or is made by, anyone but the person who deploys it.
The default moved from `studio` to `ledger` on 2026-11-15.

Every text and background pair of every look, light and dark, is measured (WCAG relative luminance, computed from the stylesheet), not
asserted: 4.5:1 for text, 3:1 for the outline of a control and the focus ring.

**The twelve principles of animation and the laws of usability, as rules that run:**

| Principle or law | The rule | Held by |
|---|---|---|
| anticipation, follow-through, slow in and slow out, arcs, squash and stretch, secondary action, exaggeration | a hover lifts, a press squashes (wider, shorter), a landing settles past its mark, the coin moves in an arc and throws sparks; four eased curves, no linear motion but a loop | `tests/design.test.ts`: the keyframes exist and are used, the squash is real, the coin's x and y are two elements |
| staging, pose to pose | one primary action a page; an action is idle, busy, done or error and the stylesheet draws the moves between; while one panel works the others step back | `lib/ui-state.ts` (every path walked), `orderTools` in `lib/design.ts`, `tests/ui-state.test.ts` |
| solid drawing in 3D, appeal | one light source above: every shadow falls down, every raised thing has a lit top edge and a visible thickness; one family of corners per look | the audit reads the shadows and the corners |
| timing (Doherty) | nothing over 400 ms; a press is answered in 80; the last staggered child is on screen inside 400; the page paints before it knows the chain | the audit; `check-design.mjs` measures the warm first byte |
| reduced motion | all motion lives in one block, for people who have not asked for less; the sparks of a landing are invisible without their animation | the audit |
| Fitts | everything pressed is at least 48 px tall, the primary action 56 px and full width on a phone; the small Copy button is pressed from 48 px | the audit |
| Hick, frequency of use | five pages, one primary action, the tools in the order they are used, the rarely used one closed | `tests/ui-state.test.ts`, `check-design.mjs` |
| Miller | the checks are read in groups of at most five; long values are shortened with the whole one a press away | `tests/ui-state.test.ts`, `check-design.mjs` |
| Postel | the boxes take an address pasted with spaces, in capitals or in a sentence, and a merchant id as `#6`; only the exact, checksummed form is shown back and sent | `tests/input.test.ts` |
| Jakob | a header with the wallet at the right and the page you are on marked, labels above fields, a skip link, familiar disclosures | `check-design.mjs` |

## Try it with your own wallet

Run it (`npm run dev`), open it in the browser that has your wallet (Chrome with MetaMask works), and put the wallet on Base Sepolia.
Connect in the header (a wallet that already allows the site shows connected at once): the page asks the wallet for an account and for the recorded network, and sends nothing. **Merchant** then
**Register** sends one transaction (a little test ETH for gas); **Read** shows what the router holds; **Pay** needs test USDC. Every
transaction is shown in full on the page before the wallet is asked, and the wallet's own screen must show the same call and nothing
else: a call the table does not list never reaches the wallet.

## What is proven and what is open

`npm run prove` (about 25 seconds) runs every line below and exits non-zero on any failure. Measured 2026-11-15: 21 checks PASS, 0 failed, in 23 seconds.

| | What | How |
|---|---|---|
| T2 | the tree hash is the same twice | `scripts/verify.mjs` |
| T3 | the lockfile installs; types and the unit tests pass (399 passed, 3 skipped that need a fork) | `npm ci --dry-run`, `npm run check` |
| T4 | the build succeeds and changes no file of the release | before and after hash |
| T5 | the pages answer (Pay, Overview, Payouts, Sales, a feature page, API, Verify, Claim); the record matches the chain (read live) | `next start`, `curl` |
| K1 | register, pay, read, claim through the **code door**; the **wallet door's** guarded writes give the same books to the unit | `tests/fork.test.ts` on a fork |
| K1b | the developer script registers, pays $1, claims | `npm run merchant -- --local` |
| K2 | the paid route answers 402; an x402 client pays 0.01 USDC and gets the answer | `npm run pay -- --local` |
| T8, T9 | the calls table; nothing else sends a transaction; no tracker; no host beyond the declared list | `tests/gate.test.ts` |
| D1 | the design rules read from the stylesheet (four looks, light and dark) and the pure laws (poses, forgiving boxes, the order of the tools) | `tests/design.test.ts`, `tests/contrast.test.ts`, `tests/input.test.ts`, `tests/ui-state.test.ts` |
| D2 | the rendered pages keep the laws, on 41 pages (every Customer, Merchant and Feature page, and the three sources of the Sales page): one h1, at most one primary action, at most seven pages in the navigation and the sidebar, the current page marked in both, no dead link, a skip link, the wallet in the header, groups of at most five, a warm first byte under 400 ms; the checker is first run on a page built to be wrong | `scripts/check-design.mjs` |
| T10 | the control: one byte changed in a pinned copy, `verify` fails and names the file | `prove-pages.sh` |

Found by trying the pages in Chrome with a real MetaMask (2026-11-13), and fixed with a test each: MetaMask rejects with plain objects,
not `Error`s, so the page said "That did not work" where it should say that the person declined (`lib/errors.ts`,
`tests/errors.test.ts`); and the wallet was on Ethereum mainnet, where the router has the same address as on Base Sepolia, so the door
now refuses to send from any network but the recorded one (`tests/wallet.test.ts`).

Second round in the same Chrome, after the person approved the site in MetaMask (2026-11-13): a reload still said "Connect wallet" although the
wallet already allowed the site, so the page now asks the wallet only what it already allows (`eth_accounts`, no popup, never moves the network) and
shows the person connected at once; and when the wallet sits on another network the header says so in a warning state with a **Switch** button
instead of failing later at the send (`restoreAccount`, `tests/wallet.test.ts`; sabotaged: a version that prompts fails the test). Measured in
Chrome with MetaMask on Ethereum mainnet: connected chip with a warning, Switch moved the wallet to Base Sepolia (chain 84532), the header followed
the wallet's `chainChanged` event and turned green, with no layout shift (the header stayed one row). Pressing Disconnect keeps the page out for
that tab only (session storage; the wallet keeps its own permission).

Also run in a browser (not part of the script, which carries no browser): `scripts/audit-contrast.browser.js` measures the contrast of the text a page actually draws, in all six looks and both modes (2026-11-15, after the swap-card Pay, the confirmation Receipt and the pool-page Venue were drawn: Pay, Receipt, Overview, Services, Other tokens and Venue, 0 pairs under the bar in all 12 look-and-mode combinations of each; the earlier control, with a lighter muted colour forced, failed in every look it was run on). It found what the token test could not: the options not chosen in a switch of tracks were muted text on a translucent track, 3.99:1 in the Studio look. The colour was darkened and that pair is now in `tests/contrast.test.ts`.

Also run in a browser: `scripts/audit-qr.browser.js` reads every QR code a page draws back with the browser's own barcode reader (it is the browser's, so it needs a Chromium-based one) and wants exactly the text printed with it: the 7 codes of `/features/qr` and the 5 posts of `/features/promote`, in the square and the tall shape and in more than one look, all read back exactly on 2026-11-15, and a covered code is not read (the control). A browser with no reader answers "not a pass", never a pass.

Also checked by hand once, in a real browser against a fork (not part of the script, which carries no browser): the pay page showed
both calls, the wallet received exactly the approval and `payToken` and nothing else, and the books matched the code door.

**Open, so you know before you rely on it:**
- the one-command setup that fetches this template by commit and checks the hash does not exist yet (`create-githat` still fetches a branch);
- private reads (Tor in the browser) are not in this draft;
- `/claim` is tested for its content, its call and its content policy, not clicked through in a browser by a script;
- the review list has never been signed by the Safe, so the ERC-1271 path is tested with a plain wallet's signature only;
- `extend/` is a README: the pages do not load files from it yet;
- no mainnet record: a mainnet entry is added only after a person reads it from the chain and a review signs it. On the live routers PaymentLanes is off (read 2026-11-13 on Base, Ethereum and Unichain: `paymentLanes()` is the zero address), so the router pushes the merchant's money to its payout address in the payment itself, a mainnet record has no lanes entry, and the Claim page does not apply there;
- the security contact in `SECURITY.md` is not set.

## What the pages never do

Evaluate text as code; load a script from anywhere; send a transaction the table does not list; send one while the wallet is on another network than the recorded one (the router has the same address on the live networks, so the door asks the wallet which network it is on at the moment of sending, not only when it connected, and sends nothing otherwise); hold a key or a secret (the three
anvil dev keys in `scripts/` and `lib/x402.ts` are public and hold only local test money); carry a tracker. They talk to
`sepolia.base.org` (the network), `sepolia.basescan.org` (explorer links), `x402.org` (the x402 test facilitator) and `sebastn.com`
(the card route), to your own wallet, and, from the server and only if you set them, to the three addresses you put in `KIT_GRAPH_URL`, `KIT_ENS_RPC` and `KIT_UNISWAP_RPC`. The browser is never
sent any of them. Each of these is checked by a test. Nothing is ever sent to a Uniswap contract: the price check and the venue only read. The share links (`wa.me`, `www.facebook.com`, `x.com`, `t.me`) are links
the visitor presses to open that site in a new tab: the page never calls them, and `tests/gate.test.ts` fails when one is written anywhere but `lib/share.ts`, or when the code that shares fetches, loads an image or a frame, or opens a socket.

## Make it yours

Pick the look with `KIT_THEME` (`ledger`, `bloom`, `studio`, `midnight`, `paper`, `mono`). Your own files go in `extend/` and `deployment.json` (your merchant id, payout, display name), which the hash leaves out, so the
template stays "byte for byte" the reviewed release. Dependencies for your own code go in `extend/package.json`, never in this one.

## Licence

The files of this template are MIT (see `LICENSE`). `@access0x1/react` is a separate package under its own licence: it is installed
unmodified and may be used only to take payments through Access0x1. The x402 packages are the x402 Foundation's; viem, Next.js and
React are theirs. Versions are exact (no `^`), so two people get the same bytes.
