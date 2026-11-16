"use client";

// A WAY TO SEND SOMETHING TO SOMEONE: WhatsApp, a text message, an email, the phone's own share sheet where there is one, and a link to copy, with Facebook, X and Telegram one press further in. Every one
// of them but Copy and the share sheet is a plain link the visitor presses (lib/share.ts says which hosts and why nothing here calls them): the page sends nothing, and fetches and loads nothing.
// Four ways are shown and the rest are behind "More ways to share" (a group is at most five, Miller). The words that go out are the caller's; the link is added the way each way adds it.

import { useSyncExternalStore } from "react";
import { SHARE_WORDS_EN, emailLink, shareLinks, smsLink, type ShareWords } from "../../lib/share";
import { CopyButton } from "../copy-button";
import { Icon } from "../icons";

const never = () => () => {};
/** Whether this browser has a share sheet: asked of the browser, so the server (and the first paint) say no, and nothing jumps when the answer is yes. */
const hasShareSheet = (): boolean => typeof navigator !== "undefined" && typeof navigator.share === "function";

/** `copy` is false where the page already has a link box with its own Copy beside it (the referral card), so the same button is not shown twice. `words` are the bar's own words (lib/share.ts shareWords). */
export function ShareBar({ text, link, subject = "", label = "Share", copy = true, words = SHARE_WORDS_EN }: { text: string; link: string; subject?: string; label?: string; copy?: boolean; words?: ShareWords }) {
  const sheet = useSyncExternalStore(never, hasShareSheet, () => false);
  const caption = `${text}\n${link}`;
  const links = shareLinks(caption, link);

  async function open() {
    try {
      await navigator.share({ text, url: link, ...(subject ? { title: subject } : {}) });
    } catch {
      // closing the share sheet is not a failure
    }
  }

  const external = { target: "_blank", rel: "noopener noreferrer" } as const;
  return (
    <div className="share-bar" role="group" aria-label={label}>
      <div className="share-row">
        {sheet && (
          <button type="button" onClick={() => void open()}>
            <Icon name="share" size={18} />
            {words.share}
          </button>
        )}
        <a className="btn" href={links.whatsapp} {...external}>
          {words.whatsapp}
          <span className="sr-only">{words.opensWhatsapp}</span>
        </a>
        <a className="btn" href={smsLink(caption)}>
          {words.sms}
        </a>
        <a className="btn" href={emailLink(subject || text.slice(0, 60), caption)}>
          <Icon name="mail" size={18} />
          {words.email}
        </a>
        {copy && <CopyButton text={link} label={words.copyLink} done={words.copied} error={words.copyFailed} />}
      </div>
      <details className="share-more">
        <summary>{words.more}</summary>
        <div className="share-row">
          <a className="btn" href={links.facebook} {...external}>
            {words.facebook}
            <span className="sr-only">{words.opensNewTab}</span>
          </a>
          <a className="btn" href={links.x} {...external}>
            {words.x}
            <span className="sr-only">{words.opensNewTab}</span>
          </a>
          <a className="btn" href={links.telegram} {...external}>
            {words.telegram}
            <span className="sr-only">{words.opensNewTab}</span>
          </a>
        </div>
        <p className="hint">{words.note}</p>
      </details>
    </div>
  );
}
