"use client";

// A PICTURE, AND THE FRAME IT LIVES IN. The frame keeps its shape (an aspect ratio) before the picture arrives, so nothing on the page jumps;
// it shows a placeholder while the picture loads, and says in words when there is no picture or it could not be loaded. A picture is described
// (`alt`) or says it is decorative (`decorative`): the TYPE refuses a picture that does neither, so it cannot be forgotten.
//
// A picture is a file (`src`) or drawn content (children: the kit's sample art). Files load lazily and decode off the main thread. There is no
// image loader and no list of remote hosts: the file is wherever the app put it. Colours come only from the theme's tokens (app/globals.css).

import { useState, type ReactNode } from "react";
import { NOTE, isRatio, pictureState, type PictureState, type Ratio } from "../../lib/media";
import { Icon } from "../icons";

type Described = { alt: string; decorative?: never } | { decorative: true; alt?: never };

export type FrameProps = Described & {
  src?: string | null;
  ratio?: Ratio;
  /** Drawn content (an inline SVG) instead of a file. It is described by `alt` like a file would be. */
  children?: ReactNode;
  /** Shows a state without a network, for the demo pages. */
  show?: Extract<PictureState, "loading" | "failed">;
};

/** The frame alone (a span), so it can sit inside a button; Picture adds a figure and a caption around it. */
export function PictureFrame(props: FrameProps) {
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const ratio: Ratio = isRatio(props.ratio) ? props.ratio : "4/3";
  const drawn = props.children !== undefined && props.children !== null;
  const state: PictureState = drawn ? "ready" : (props.show ?? pictureState({ src: props.src, loaded, failed }));
  const words = props.decorative ? "" : props.alt;
  const described = drawn && !props.decorative;
  return (
    <span className="picture-frame" data-ratio={ratio} data-state={state} role={described ? "img" : undefined} aria-label={described ? words : undefined}>
      {drawn && props.children}
      {!drawn && props.src && state !== "failed" && (
        // A plain img on purpose: the frame already fixes the shape, loads lazily and has its own failed state, and next/image would add a loader and a list of remote hosts.
        <img src={props.src} alt={words} loading="lazy" decoding="async" onLoad={() => setLoaded(true)} onError={() => setFailed(true)} />
      )}
      {state === "loading" && <span className="skeleton picture-skeleton" aria-hidden="true" />}
      {state === "none" && (
        <span className="picture-note" role="status">
          <Icon name="image" size={22} />
          {NOTE.pictureNone}
        </span>
      )}
      {state === "failed" && (
        <span className="picture-note" role="alert">
          <Icon name="alert" size={22} />
          {NOTE.pictureFailed}
        </span>
      )}
    </span>
  );
}

export type PictureProps = FrameProps & { caption?: ReactNode };

export function Picture({ caption, ...frame }: PictureProps) {
  return (
    <figure className="picture">
      <PictureFrame {...(frame as FrameProps)} />
      {caption && <figcaption>{caption}</figcaption>}
    </figure>
  );
}
