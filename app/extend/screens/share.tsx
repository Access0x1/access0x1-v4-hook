"use client";

// SEND IT: everything a person who does not code needs to bring someone to Mandate, on one page. Pick what the link opens (put money in,
// take it out, or what Mandate is), then copy it, send it (WhatsApp, text, email, X, Facebook, Telegram, the phone's own sheet), print or
// save its QR code, or post a picture on Instagram. Every part is the template's own (components/kit): the code, the card, the picture and
// the share bar are drawn in this browser and sent nowhere. Nothing here moves money; the pages the links open do that, after a wallet asks.

import { useState } from "react";
import { ChoiceGroup } from "../../components/kit/choice";
import { CopyField } from "../../components/kit/copy-field";
import { PostGallery, type GalleryPost } from "../../components/kit/promote";
import { Qr } from "../../components/kit/qr";
import { QrActions } from "../../components/kit/qr-actions";
import { ShareBar } from "../../components/kit/share";
import { NotDeployed, PageFrame } from "../components/frame";
import { useLoadNet } from "../components/net-link";
import { shareLinks, type ShareLink } from "../components/site";
import { isTestChain, mandate, type MandateRecord } from "../deployment";

type Choice = ShareLink;
const shown = (link: string) => link.replace(/^https:\/\//, "");

/** A link that opens a page with buttons says which money its pool holds: test coins on the test network, real money on Base, Unichain or
 *  Ethereum (the network switch); the link to what Mandate is says where it is live instead. */
export const testNote = (c: Choice, chainName: string, test: boolean = isTestChain(mandate.chainId)): string =>
  c.key === "home" ? "" : test ? ` Test coins only, on ${chainName}.` : ` Real money, on ${chainName}.`;

/** The picture for Instagram, a status or a story: the same words as the link, the address printed on it, its QR code on it. */
export function postOf(c: Choice, chainName: string, test: boolean = isTestChain(mandate.chainId)): GalleryPost {
  return {
    kind: "book",
    title: `The picture for "${c.label}"`,
    headline: c.key === "exit" ? "Your money out, any time." : "Your coins, working where the swaps are.",
    sub: `${c.words}${testNote(c, chainName, test)}`,
    cta: c.label,
    link: c.link,
    alt: `Access0x1 Hook: ${c.label}. ${c.words}`,
  };
}

export function SharePage({ rec = mandate }: { rec?: MandateRecord }) {
  const [key, setKey] = useState<Choice["key"]>("money");
  // every link, its QR code and its picture name this load's network ("test" until the page runs: net-link.tsx)
  const links = shareLinks(useLoadNet() ?? "test");
  const c = links.find((x) => x.key === key) ?? links[0];
  const test = isTestChain(rec.chainId);
  const text = `${c.words}${testNote(c, rec.chainName, test)}`;
  return (
    <PageFrame
      title="Send the hook to someone"
      lead="A link, a QR code or a picture. Nothing here sends money."
    >
      {!rec.deployed && <NotDeployed chainName={rec.chainName} />}

      <div className="panel stack">
        <ChoiceGroup
          legend="1. What should the link open?"
          name="share-what"
          options={links.map((x) => ({ id: x.key, name: x.label, detail: x.words }))}
          value={key}
          onChange={(id) => setKey(id as Choice["key"])}
        />
      </div>

      <div className="panel stack">
        <h2>2. Send the link</h2>
        <CopyField id="share-link" label="The link" value={c.link} copyLabel="Copy" done="Copied." />
        <ShareBar text={text} link={c.link} subject="Access0x1 Hook" label="Send it" copy={false} />
      </div>

      <div className="panel stack">
        <h2>3. Print or save its QR code</h2>
        <Qr value={c.link} label={`Access0x1 Hook: ${c.label}`} />
        {c.key === "exit" ? (
          <p className="muted">Save or show this code from here; the printed card is for joining, so it is offered for the other two links.</p>
        ) : (
          <QrActions id={`share-qr-${c.key}`} value={c.link} label={`Access0x1 Hook: ${c.label}`} name="Access0x1 Hook" slug={`access0x1-hook-${c.key}`} kind="join" />
        )}
      </div>

      <div className="panel stack">
        <h2>4. Post a picture (Instagram, a status, a story)</h2>
        <PostGallery id={`share-post-${c.key}`} posts={[postOf(c, rec.chainName, test)]} slug={`access0x1-hook-${c.key}`} linkText={shown(c.link)} name="Access0x1 Hook" />
      </div>
    </PageFrame>
  );
}
