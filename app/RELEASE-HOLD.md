# Release hold

This template is **held**. Nothing here has been published and nothing should be until the owner lifts the hold. The source of truth is
this folder (`apps/githat-next/starters/immutable/`), like the other starters; a public repository, an npm package or a listing is made
only by the owner, in the steps below.

## What keeps it unreleased today

- It is **not** in `packages/create-githat/src/create.js` (`TEMPLATES`), so no command can fetch it.
- It is **not** on `apps/githat-next/app/(marketing)/starters/page.tsx`.
- There is **no** repository `GitHat-IO/githat-starter-immutable`, and no `GITHAT_TEMPLATE_REPO` points at one.
- `package.json` has `"private": true`: `npm publish` is refused.
- `README.md` opens with a DRAFT banner.

## Before release (owner steps, in this order)

1. **Security contact.** Fill in `SECURITY.md` (an address that is read, and the time promised to answer). Release blocker.
2. **The open items in the README** are either built or stated as limits in the released README. The ones that change what a person
   can rely on: the one-command setup that fetches by commit and checks the hash; private reads; the review list signed by the Safe
   (its ERC-1271 check on chain).
3. **Words.** Run the public-words check on the README, the page text and `SECURITY.md`.
4. **Leak check** (kept outside this folder, so this template never carries the terms it looks for): it must find nothing in every
   file of the unpacked template. One match fails the release.
5. **Remove this file** and the DRAFT banner from the README. Then `npm ci`, `npm run check`, `npm run prove`.
6. **Pin.** `npm run pin`, commit `PINNED.json`, note the commit. The tree hash in `PINNED.json` and the commit are what the CLI entry
   and the review list name.
7. **Review list entry** for that tree hash, signed by the Safe. Listing is published with its note.
8. **Public repository** `GitHat-IO/githat-starter-immutable` (follow `docs/PUBLISH-TEMPLATE.md`; tick "Template repository").
9. **`create-githat` and `@githat/cli`**: add the pinned entry (`repo`, `commit`, `treeHash`), fetch by commit, verify the files'
   hash, refuse a revoked hash, and publish from the owner's npm account. The unscoped npm package `githat` belongs to someone else:
   never print `npx githat ...`; the command is `npx @githat/cli immutable-app` once published.
10. **Starters page**: add the entry.

Every step after 1 needs the owner's hands (a public repository, a signature, an npm publish).
