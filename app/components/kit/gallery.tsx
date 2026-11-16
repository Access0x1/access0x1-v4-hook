"use client";

// A GALLERY: one large picture and four small, never more than five at once (Miller), and a viewer for all of them. The viewer is the browser's
// own <dialog>, opened with showModal(): focus is held inside it, Escape closes it, and focus returns to the picture that opened it, with no
// script of ours doing any of that. Arrow keys move between pictures and wrap around the ends, a press on the dark area closes it, and every
// button in it is a full-size target.

import { useRef, useState, type KeyboardEvent, type MouseEvent, type ReactNode } from "react";
import { counter, mosaic, stepIndex } from "../../lib/media";
import { Icon } from "../icons";
import { Picture, PictureFrame } from "./picture";

export type GalleryItem = { id: string; alt: string; caption?: string; src?: string; art?: ReactNode };

export function Gallery({ items, label }: { items: readonly GalleryItem[]; label: string }) {
  const viewer = useRef<HTMLDialogElement>(null);
  const [at, setAt] = useState(0);

  if (items.length === 0) {
    return (
      <div className="empty">
        <span className="tile">
          <Icon name="image" size={26} />
        </span>
        <p>
          <strong>No pictures yet</strong>
        </p>
        <p className="muted">When pictures are added they appear here, one large and four small.</p>
      </div>
    );
  }

  const { shown, hidden } = mosaic(items);
  const current = items[at] ?? items[0];
  const open = (index: number) => {
    setAt(index);
    viewer.current?.showModal();
  };
  const step = (delta: number) => setAt((index) => stepIndex(index, delta, items.length));
  const onKey = (event: KeyboardEvent<HTMLDialogElement>) => {
    if (event.key === "ArrowLeft") step(-1);
    if (event.key === "ArrowRight") step(1);
  };
  const onBackdrop = (event: MouseEvent<HTMLDialogElement>) => {
    if (event.target === viewer.current) viewer.current?.close();
  };

  return (
    <section className="gallery" aria-label={label}>
      <ul className="mosaic">
        {shown.map((item, index) => (
          <li key={item.id}>
            <button type="button" className="thumb" onClick={() => open(index)} aria-label={`Open picture ${index + 1} of ${items.length}: ${item.alt}`}>
              <PictureFrame alt={item.alt} src={item.src} ratio="1/1">
                {item.art}
              </PictureFrame>
            </button>
          </li>
        ))}
      </ul>
      {hidden > 0 && (
        <button type="button" onClick={() => open(0)}>
          <Icon name="image" size={18} />
          Show all {items.length} pictures
        </button>
      )}
      <dialog ref={viewer} className="lightbox" aria-label={`${label}: viewer`} onKeyDown={onKey} onClick={onBackdrop}>
        <div className="lightbox-bar">
          <strong aria-live="polite">{counter(at, items.length)}</strong>
          <button type="button" onClick={() => viewer.current?.close()}>
            <Icon name="close" size={18} />
            Close
          </button>
        </div>
        {current && (
          <Picture alt={current.alt} src={current.src} ratio="3/2" caption={current.caption}>
            {current.art}
          </Picture>
        )}
        <div className="lightbox-nav">
          <button type="button" onClick={() => step(-1)} disabled={items.length < 2}>
            <Icon name="left" size={18} />
            Previous
          </button>
          <button type="button" onClick={() => step(1)} disabled={items.length < 2}>
            Next
            <Icon name="right" size={18} />
          </button>
        </div>
      </dialog>
    </section>
  );
}
