"use client";

// THE POSTS OF A BUSINESS, DRAWN IN THE VISITOR'S OWN BROWSER AND SHARED FROM IT. A port of ClickReserv's Promote page (components/promote/PostGallery.tsx): lib/share.ts says which posts a business has and
// what they say, lib/post-layout.ts decides where everything goes, and this file draws the picture on a canvas with the device's own fonts (which is why a name in Arabic, Hindi, Thai or Chinese comes
// out right). The picture is never sent anywhere: the same canvas is the preview, the download and what the phone's share sheet gets. Where a browser cannot share a picture it can be saved and the
// words copied, and four sites open their own share window by address (components/kit/share.tsx).
//
// What is different here from ClickReserv: the colours are the LOOK'S (read from the tokens, so the post is in whichever look the visitor chose and is drawn again when they change it), the QR code is
// drawn straight from lib/qr.ts's squares (no image to load, nothing fetched), and with no logo the post wears the round plate of the business's initials.

import { useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import { layoutPost, type Measure, type PostLayout } from "../../lib/post-layout";
import { QR_QUIET_ZONE, encodeQr } from "../../lib/qr";
import { POST_FORMATS, captionOf, initialsOf, postFileName, type Post, type PostFormat, type PostTheme } from "../../lib/share";
import { Banner } from "./banner";
import { ChoiceGroup } from "./choice";
import { ShareBar } from "./share";

export type PromoWords = {
  formatLabel: string;
  formatSquare: string;
  formatStory: string;
  captionLabel: string;
  share: string;
  download: string;
  copy: string;
  copied: string;
  shared: string;
  shareFailed: string;
  preparing: string;
  instagramTip: string;
};

export const PROMO_WORDS_EN: PromoWords = {
  formatLabel: "Shape",
  formatSquare: "Square, for the feed",
  formatStory: "Tall, for stories",
  captionLabel: "Words that go with it",
  share: "Share the picture",
  download: "Save the picture",
  copy: "Copy the words",
  copied: "Copied.",
  shared: "Shared.",
  shareFailed: "That did not work. Save the picture and copy the words instead.",
  preparing: "Drawing the picture…",
  instagramTip: "Instagram and TikTok take a picture from your phone's share sheet: press Share the picture on your phone, or save it here and post it from the app.",
};

export type GalleryPost = Post & { title: string };

const FONT = '"Helvetica Neue", Helvetica, Arial, "Segoe UI", Roboto, "Noto Sans", system-ui, sans-serif';

/** The colours of the look the visitor chose, as the browser resolves them now (light or dark): a post is drawn from these, never from colours typed here. */
function readTheme(host: HTMLElement): PostTheme {
  const probe = document.createElement("span");
  probe.style.position = "absolute";
  probe.style.visibility = "hidden";
  probe.style.pointerEvents = "none";
  host.appendChild(probe);
  const resolve = (token: string, prop: "color" | "backgroundColor"): string => {
    probe.style.color = "";
    probe.style.backgroundColor = "";
    probe.style[prop] = `var(${token})`;
    return getComputedStyle(probe)[prop];
  };
  const theme: PostTheme = {
    bg: resolve("--color-bg", "backgroundColor"),
    ink: resolve("--color-text", "color"),
    muted: resolve("--color-muted", "color"),
    accent: resolve("--color-accent", "backgroundColor"),
    onAccent: resolve("--color-accent-text", "color"),
    // the code is dark on light in every look: these two are the one pair a look never changes
    qrDark: resolve("--qr-dark", "color"),
    qrLight: resolve("--qr-light", "backgroundColor"),
  };
  probe.remove();
  return theme;
}

/** Changes when the visitor changes the look or the light and dark side (or their system does), so a drawn post is drawn again in the new colours. */
function useLookKey(): string {
  return useSyncExternalStore(
    (notify) => {
      const observer = new MutationObserver(notify);
      observer.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme", "data-scheme"] });
      const dark = window.matchMedia("(prefers-color-scheme: dark)");
      dark.addEventListener("change", notify);
      return () => {
        observer.disconnect();
        dark.removeEventListener("change", notify);
      };
    },
    () => `${document.documentElement.dataset.theme ?? ""}|${document.documentElement.dataset.scheme ?? ""}|${window.matchMedia("(prefers-color-scheme: dark)").matches}`,
    () => "",
  );
}

function roundRect(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number) {
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.arcTo(x + w, y, x + w, y + h, r);
  ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r);
  ctx.arcTo(x, y, x + w, y, r);
  ctx.closePath();
}

type Painting = { theme: PostTheme; initials: string; rtl: boolean; qr: boolean[][] | null };

function paint(ctx: CanvasRenderingContext2D, L: PostLayout, s: Painting) {
  const { theme } = s;
  ctx.direction = s.rtl ? "rtl" : "ltr";
  ctx.fillStyle = theme.bg;
  ctx.fillRect(0, 0, L.width, L.height);
  // the band across the top and the bottom, in the look's accent
  ctx.fillStyle = theme.accent;
  ctx.fillRect(0, 0, L.width, L.bandH);
  ctx.fillRect(0, L.height - L.bandH, L.width, L.bandH);

  // the business's initials on a round plate
  const cx = L.logo.x + L.logo.size / 2;
  const cy = L.logo.y + L.logo.size / 2;
  ctx.fillStyle = theme.accent;
  ctx.beginPath();
  ctx.arc(cx, cy, L.logo.size / 2, 0, Math.PI * 2);
  ctx.fill();
  ctx.fillStyle = theme.onAccent;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.font = `700 ${Math.round(L.logo.size * 0.4)}px ${FONT}`;
  ctx.fillText(s.initials, cx, cy + L.logo.size * 0.02);

  // the words
  ctx.textAlign = "center";
  ctx.textBaseline = "top";
  ctx.fillStyle = theme.ink;
  ctx.font = `700 ${L.headline.px}px ${FONT}`;
  L.headline.lines.forEach((line, i) => ctx.fillText(line, L.width / 2, L.headline.y + i * L.headline.lineHeight + (L.headline.lineHeight - L.headline.px) / 2));
  if (L.sub) {
    ctx.fillStyle = theme.muted;
    ctx.font = `400 ${L.sub.px}px ${FONT}`;
    const sub = L.sub;
    sub.lines.forEach((line, i) => ctx.fillText(line, L.width / 2, sub.y + i * sub.lineHeight + (sub.lineHeight - sub.px) / 2));
  }

  // the button
  ctx.fillStyle = theme.accent;
  roundRect(ctx, L.cta.x, L.cta.y, L.cta.w, L.cta.h, L.cta.h / 2);
  ctx.fill();
  ctx.fillStyle = theme.onAccent;
  ctx.textBaseline = "middle";
  ctx.font = `700 ${L.cta.px}px ${FONT}`;
  ctx.fillText(L.cta.text, L.width / 2, L.cta.y + L.cta.h / 2 + L.cta.px * 0.04);

  // the address, and the QR code on a light square (a scanner reads dark on light, in every look)
  ctx.save();
  ctx.beginPath();
  ctx.rect(L.footer.textAnchor === "left" ? L.footer.textX : L.footer.textX - L.footer.textMaxW, L.footer.y, L.footer.textMaxW, L.footer.h);
  ctx.clip();
  ctx.fillStyle = theme.muted;
  ctx.textAlign = L.footer.textAnchor;
  ctx.textBaseline = "middle";
  ctx.font = `400 ${L.footer.textPx}px ${FONT}`;
  ctx.fillText(L.footer.text, L.footer.textX, L.footer.y + L.footer.h / 2);
  ctx.restore();
  if (L.footer.qr && s.qr) {
    const q = L.footer.qr;
    ctx.fillStyle = theme.qrLight;
    roundRect(ctx, q.x - 10, q.y - 10, q.size + 20, q.size + 20, 16);
    ctx.fill();
    ctx.fillStyle = theme.qrDark;
    const cell = q.size / (s.qr.length + 2 * QR_QUIET_ZONE);
    s.qr.forEach((row, y) =>
      row.forEach((dark, x) => {
        if (dark) ctx.fillRect(q.x + (x + QR_QUIET_ZONE) * cell, q.y + (y + QR_QUIET_ZONE) * cell, Math.ceil(cell), Math.ceil(cell));
      }),
    );
  }
}

/** Whether this browser can hand a picture to the phone's share sheet: asked of the browser, so the server (and the first paint) say no. */
const canShareFiles = (): boolean => {
  try {
    return typeof navigator.canShare === "function" && navigator.canShare({ files: [new File(["x"], "post.png", { type: "image/png" })] });
  } catch {
    return false;
  }
};
const never = () => () => {};

type CardProps = { gid: string; post: GalleryPost; format: PostFormat; slug: string; initials: string; linkText: string; rtl: boolean; words: PromoWords };

function PostCard({ gid, post, format, slug, initials, linkText, rtl, words }: CardProps) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const blobRef = useRef<Blob | null>(null);
  const [caption, setCaption] = useState(() => captionOf(post));
  const [status, setStatus] = useState<"" | "copied" | "shared" | "failed">("");
  const canShare = useSyncExternalStore(never, canShareFiles, () => false);
  const look = useLookKey();
  const { width, height } = POST_FORMATS[format];
  // The picture is ready when the one drawn is the one these words, shape and colours ask for: a change of any of them makes it not ready again at once, with nothing to reset.
  const drawKey = JSON.stringify([post.kind, post.headline, post.sub, post.cta, post.link, format, look, linkText, rtl, initials]);
  const [drawn, setDrawn] = useState("");
  const ready = drawn === drawKey;
  // The squares of the code, worked out once for a link (typing in the words box draws the picture again, not the code).
  const qr = useMemo(() => {
    const result = encodeQr(post.link, { ecc: "M" });
    return result.ok ? result.modules : null;
  }, [post.link]);

  useEffect(() => {
    const canvas = canvasRef.current;
    const ctx = canvas?.getContext("2d");
    if (!canvas || !ctx) return;
    let cancelled = false;
    canvas.width = width;
    canvas.height = height;
    const measure: Measure = (text, px, weight) => {
      ctx.font = `${weight} ${px}px ${FONT}`;
      return ctx.measureText(text).width;
    };
    const layout = layoutPost(format, { headline: post.headline, sub: post.sub, cta: post.cta, linkText, hasQr: qr !== null, rtl }, measure);
    paint(ctx, layout, { theme: readTheme(canvas.parentElement ?? document.body), initials, rtl, qr });
    canvas.toBlob((blob) => {
      blobRef.current = blob;
      if (!cancelled) setDrawn(drawKey);
    }, "image/png");
    return () => {
      cancelled = true;
    };
    // Everything the picture is drawn from is in drawKey (the words, the shape, the look, the address), and the code is worked out from the link that is in it.
  }, [drawKey, width, height, qr, format, post.headline, post.sub, post.cta, linkText, rtl, initials]);

  const file = () => new File([blobRef.current as Blob], postFileName(slug, post.kind, format), { type: "image/png" });

  async function share() {
    if (!blobRef.current) return;
    try {
      await navigator.share({ files: [file()], text: caption });
      setStatus("shared");
    } catch (error) {
      // closing the share sheet is not a failure
      if ((error as { name?: string }).name !== "AbortError") setStatus("failed");
    }
  }

  function download() {
    if (!blobRef.current) return;
    const url = URL.createObjectURL(blobRef.current);
    const a = document.createElement("a");
    a.href = url;
    a.download = postFileName(slug, post.kind, format);
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 2000);
  }

  async function copy() {
    try {
      await navigator.clipboard.writeText(caption);
      setStatus("copied");
    } catch {
      setStatus("failed");
    }
  }

  const id = `${gid}-${post.kind}`;
  return (
    <article className="panel post-card" aria-labelledby={`${id}-title`}>
      <h3 id={`${id}-title`}>{post.title}</h3>
      {/* The picture. Its box has its shape before it is drawn, so the page does not move. */}
      <div className="post-frame" data-format={format} style={{ aspectRatio: `${width} / ${height}` }}>
        <canvas ref={canvasRef} role="img" aria-label={post.alt} width={width} height={height} data-ready={ready ? "true" : "false"} />
      </div>
      {!ready && (
        <p role="status" className="hint">
          {words.preparing}
        </p>
      )}
      <div className="field">
        <label htmlFor={`${id}-caption`}>{words.captionLabel}</label>
        <textarea
          id={`${id}-caption`}
          value={caption}
          rows={4}
          dir="auto"
          onChange={(e) => {
            setCaption(e.target.value);
            setStatus("");
          }}
        />
      </div>
      <div className="post-actions">
        {canShare && (
          <button type="button" disabled={!ready} onClick={() => void share()}>
            {words.share}
          </button>
        )}
        <button type="button" disabled={!ready} onClick={download}>
          {words.download}
        </button>
        <button type="button" onClick={() => void copy()}>
          {words.copy}
        </button>
      </div>
      <ShareBar text={captionOf(post).split("\n")[0] ?? post.headline} link={post.link} subject={post.headline} label={`Send ${post.title}`} />
      <p role="status" aria-live="polite" className="hint" data-kind={status === "failed" ? "error" : undefined}>
        {status === "copied" ? words.copied : status === "shared" ? words.shared : status === "failed" ? words.shareFailed : ""}
      </p>
    </article>
  );
}

/**
 * The posts, in the shape the visitor chooses: the square the feed shows, or the tall one a story shows. `id` is this gallery's own name on the page: two galleries on one page must not share
 * the radio group of their shape, or the labels of their words (a radio group is named by `name` across the whole page, so one gallery would change the other).
 */
export function PostGallery({ id, posts, slug, linkText, name, rtl = false, words = PROMO_WORDS_EN }: { id: string; posts: GalleryPost[]; slug: string; linkText: string; name: string; rtl?: boolean; words?: PromoWords }) {
  const [format, setFormat] = useState<PostFormat>("square");
  const initials = initialsOf(name);
  if (posts.length === 0) return <Banner tone="info" title="No posts yet">A business gets its first post as soon as it has a name and a booking link.</Banner>;
  return (
    <div className="post-gallery">
      <ChoiceGroup
        legend={words.formatLabel}
        name={`${id}-format`}
        value={format}
        onChange={(choice) => setFormat(choice as PostFormat)}
        options={[
          { id: "square", name: words.formatSquare },
          { id: "story", name: words.formatStory },
        ]}
      />
      <div className="post-grid">
        {posts.map((post) => (
          <PostCard key={post.kind} gid={id} post={post} format={format} slug={slug} initials={initials} linkText={linkText} rtl={rtl} words={words} />
        ))}
      </div>
      <p className="hint">{words.instagramTip}</p>
    </div>
  );
}
