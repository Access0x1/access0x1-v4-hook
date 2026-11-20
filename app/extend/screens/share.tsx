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
import { SHARE_LINKS } from "../components/site";
import { mandate, type MandateRecord } from "../deployment";

type Choice = (typeof SHARE_LINKS)[number];
const shown = (link: string) => link.replace(/^https:\/\//, "");

/** The picture for Instagram, a status or a story: the same words as the link, the address printed on it, its QR code on it. */
export function postOf(c: Choice, chainName: string): GalleryPost {
  return {
    kind: "book",
    title: `The picture for "${c.label}"`,
    headline: c.key === "exit" ? "Your money out, any time." : "Your coins, working where the swaps are.",
    sub: `${c.words} Test coins only, on ${chainName}.`,
    cta: c.label,
    link: c.link,
    alt: `Mandate: ${c.label}. ${c.words}`,
  };
}

export function SharePage({ rec = mandate }: { rec?: MandateRecord }) {
  const [key, setKey] = useState<Choice["key"]>("money");
  const c = SHARE_LINKS.find((x) => x.key === key) ?? SHARE_LINKS[0];
  const text = `${c.words} Test coins only, on ${rec.chainName}.`;
  return (
    <PageFrame
      title="Send Mandate to someone"
      lead="A link, a QR code to print, or a picture to post. Pick what it opens; the rest follows. Nothing here sends money: the page the link opens asks the person's own wallet."
    >
      {!rec.deployed && <NotDeployed chainName={rec.chainName} />}

      <div className="panel stack">
        <ChoiceGroup
          legend="1. What should the link open?"
          name="share-what"
          options={SHARE_LINKS.map((x) => ({ id: x.key, name: x.label, detail: x.words }))}
          value={key}
          onChange={(id) => setKey(id as Choice["key"])}
        />
      </div>

      <div className="panel stack">
        <h2>2. Send the link</h2>
        <CopyField id="share-link" label="The link" value={c.link} copyLabel="Copy" done="Copied." />
        <ShareBar text={text} link={c.link} subject="Mandate" label="Send it" copy={false} />
      </div>

      <div className="panel stack">
        <h2>3. Print or save its QR code</h2>
        <p className="muted">A phone camera opens the link. Print the card for a counter or a window, or save the code to put on your own flyer.</p>
        <Qr value={c.link} label={`Mandate: ${c.label}`} />
        {c.key === "exit" ? (
          <p className="muted">Save or show this code from here; the printed card is for joining, so it is offered for the other two links.</p>
        ) : (
          <QrActions id={`share-qr-${c.key}`} value={c.link} label={`Mandate: ${c.label}`} name="Mandate" slug={`mandate-${c.key}`} kind="join" />
        )}
      </div>

      <div className="panel stack">
        <h2>4. Post a picture (Instagram, a status, a story)</h2>
        <PostGallery id={`share-post-${c.key}`} posts={[postOf(c, rec.chainName)]} slug={`mandate-${c.key}`} linkText={shown(c.link)} name="Mandate" />
      </div>
    </PageFrame>
  );
}
