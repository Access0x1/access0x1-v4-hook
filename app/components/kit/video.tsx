"use client";

// A VIDEO PLAYER THAT KEEPS ITS PROMISES. It never starts by itself (no autoplay), fetches nothing until it is played (preload none: opening the
// page costs the visitor no video data), uses the browser's own controls (which work with a keyboard and a screen reader), has a place for
// captions and says plainly when there are none, and loads no one else's script (no embed: a player that is someone else's code tells that
// someone who watches what). Without a source, or when the file cannot be played, it says so in words instead of showing a dead black box.

import { useState, type ReactNode } from "react";
import { NOTE, videoState } from "../../lib/media";
import { Icon } from "../icons";

export type VideoProps = {
  /** What the video is, in words: its accessible name. */
  title: string;
  src?: string | null;
  type?: string;
  poster?: string;
  captions?: { src: string; lang: string; label: string };
  caption?: ReactNode;
  /** Shows the failed state without a network, for the demo pages. */
  show?: "failed";
};

export function Video(props: VideoProps) {
  const [failed, setFailed] = useState(false);
  const state = props.show === "failed" ? "failed" : videoState({ src: props.src, failed });
  return (
    <figure className="video" data-state={state}>
      <div className="video-frame">
        {state === "ready" && props.src && (
          <video controls preload="none" playsInline poster={props.poster} aria-label={props.title} onError={() => setFailed(true)}>
            <source src={props.src} type={props.type} onError={() => setFailed(true)} />
            {props.captions && <track kind="captions" src={props.captions.src} srcLang={props.captions.lang} label={props.captions.label} />}
            Your browser cannot play this video. <a href={props.src}>Download it</a>.
          </video>
        )}
        {state === "none" && (
          <span className="video-note" role="status">
            <Icon name="video" size={24} />
            {NOTE.videoNone}
          </span>
        )}
        {state === "failed" && (
          <span className="video-note" role="alert">
            <Icon name="alert" size={24} />
            {NOTE.videoFailed}
          </span>
        )}
      </div>
      <figcaption>
        <span className="chip" data-state={props.captions ? undefined : "unknown"}>
          {props.captions ? `Captions: ${props.captions.label}` : "No captions yet"}
        </span>
        {props.caption}
      </figcaption>
    </figure>
  );
}
