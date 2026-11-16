# Security

**Contact: not set yet.** This is a release blocker: the address and the time we promise to answer go here before this template is released.

## What to report

- a way for a page to build or send a transaction that is not in the calls table (`lib/calls.ts`);
- a difference between what a page shows and what the wallet is asked to sign;
- a way to make the self-check say "match" or "reviewed" when it is not;
- impersonation, a hidden request to a host that is not declared in the README, or a link that leads somewhere else than it says;
- anything that hides or breaks the way to claim what a merchant is owed.

Never send a private key, a seed phrase or a password. Nothing in this template needs one.

## What a revocation does and does not do

A revocation of a release on the review list changes what GitHat's list, hosting and badge say about it: the command refuses that hash
and prints why, and a page that checks the list shows REVOKED. It cannot touch the contracts. It cannot stop anyone running the same
files from their own disk, where they remain checkable by their hash. It cannot rewrite history: the list is append-only.
