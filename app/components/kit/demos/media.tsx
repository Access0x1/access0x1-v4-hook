// THE DEMOS OF THE MEDIA FEATURES: each in every state (ready, loading, nothing yet, could not be loaded), with sample content from lib/sample.ts.
// The page around them (app/features/[slug]/page.tsx) carries the Sample data tag.

import type { ReactNode } from "react";
import { SAMPLE_PICTURES, SAMPLE_VIDEO } from "../../../lib/sample";
import { Gallery } from "../gallery";
import { Picture } from "../picture";
import { SampleArt } from "../sample-art";
import { Video } from "../video";

const Cell = ({ title, children }: { title: string; children: ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    {children}
  </div>
);

const [dawn, stripes, dots, waves] = SAMPLE_PICTURES;

export function PictureDemo() {
  return (
    <>
      <section className="panel" aria-labelledby="picture-ready">
        <h2 id="picture-ready">Ready</h2>
        <p className="muted">The frame keeps its shape before the picture arrives, so nothing on the page jumps. Four shapes: 1:1, 4:3 (the default), 3:2 and 16:9.</p>
        <div className="demo-grid">
          <Cell title="4:3, with a caption">
            <Picture alt={dawn.alt} caption={dawn.caption}>
              <SampleArt scene="dawn" />
            </Picture>
          </Cell>
          <Cell title="1:1">
            <Picture alt={dots.alt} ratio="1/1" caption={dots.caption}>
              <SampleArt scene="dots" />
            </Picture>
          </Cell>
          <Cell title="16:9">
            <Picture alt={waves.alt} ratio="16/9" caption={waves.caption}>
              <SampleArt scene="waves" />
            </Picture>
          </Cell>
        </div>
      </section>
      <section className="panel" aria-labelledby="picture-states">
        <h2 id="picture-states">When it is not ready</h2>
        <p className="muted">A picture that is still loading, one that has not been added, and one that could not be loaded each say so in words, in the same frame.</p>
        <div className="demo-grid">
          <Cell title="Loading">
            <Picture alt="A picture that is still loading" show="loading" />
          </Cell>
          <Cell title="No picture yet">
            <Picture alt="A picture that has not been added yet" />
          </Cell>
          <Cell title="Could not be loaded">
            <Picture alt="A picture that could not be loaded" src="/sample/missing.jpg" show="failed" />
          </Cell>
        </div>
      </section>
      <section className="panel" aria-labelledby="picture-words">
        <h2 id="picture-words">Words, always</h2>
        <p>
          A picture is described in words (<code>alt</code>) or says it is decorative (<code>decorative</code>). The type refuses a picture that does neither, so it cannot be forgotten, and
          a test fails the build if an image in the pages has no description. The pictures above are drawn from the colours of the look you chose, so they change with it.
        </p>
        <Picture decorative ratio="16/9">
          <SampleArt scene="stripes" />
        </Picture>
        <p className="muted">That one is decorative: {stripes.caption.toLowerCase()} adds nothing a person needs, so a screen reader skips it.</p>
      </section>
    </>
  );
}

export function GalleryDemo() {
  return (
    <>
      <section className="panel" aria-labelledby="gallery-full">
        <h2 id="gallery-full">Eight pictures</h2>
        <p className="muted">One large and four small, never more than five at once. &ldquo;Show all 8 pictures&rdquo; opens the viewer: the arrow keys move, Escape closes, and focus comes back to where you were.</p>
        <Gallery
          label="Sample pictures"
          items={SAMPLE_PICTURES.map((p) => ({ id: p.id, alt: p.alt, caption: p.caption, art: <SampleArt scene={p.id} /> }))}
        />
      </section>
      <section className="panel" aria-labelledby="gallery-empty">
        <h2 id="gallery-empty">Nothing yet</h2>
        <Gallery label="An empty gallery" items={[]} />
      </section>
    </>
  );
}

export function VideoDemo() {
  return (
    <>
      <section className="panel" aria-labelledby="video-ready">
        <h2 id="video-ready">Ready</h2>
        <p className="muted">It does not start by itself and fetches nothing until you press play. The controls are the browser&apos;s own, so they work with a keyboard and a screen reader.</p>
        <Video {...SAMPLE_VIDEO} caption="Four seconds of sample colour, made for the kit." />
      </section>
      <section className="panel" aria-labelledby="video-states">
        <h2 id="video-states">When there is nothing to play</h2>
        <div className="demo-grid">
          <Cell title="No video yet">
            <Video title="A video that has not been added yet" />
          </Cell>
          <Cell title="Could not be played">
            <Video title="A video that could not be played" src="/sample/missing.mp4" show="failed" />
          </Cell>
        </div>
      </section>
      <section className="panel" aria-labelledby="video-rules">
        <h2 id="video-rules">What it will not do</h2>
        <ul>
          <li>Start by itself. There is no autoplay.</li>
          <li>Fetch video data before you press play.</li>
          <li>Load someone else&apos;s player or script. There is no embed, so nobody learns what you watch.</li>
        </ul>
      </section>
    </>
  );
}
