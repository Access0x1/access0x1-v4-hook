// THE DEMO OF A BUSINESS'S COLOUR: the picker with nothing in it (type a colour, or choose one, and the page shows what it will look like in light and in dark, and says in words which roles kept it and which
// took a deeper or lighter tone of the same hue), then three sample colours that are hard on purpose: a pale yellow that cannot be read as text on white, a dark navy that cannot be read on a dark page, and a
// mid red that is almost right in both. For each, a sample of the four roles in light and in dark over the look the visitor is on, a sentence per role, and the tightest check in every look, because the
// colour is measured against all six at once (a visitor can change the look after the page was drawn). The colours are made up and say so; the sample tag on the page says so too.

import { ACCENT_WORDS_EN, ALL_LOOKS, SIDES, accentAudit, lookSentences } from "../../../lib/accent";
import { AccentLines, AccentPicker } from "../accent-picker";
import { AccentPreview } from "../brand-accent";

/** Three made-up colours a business might pick: each fails a different role in a different mode, so the demo shows every kind of replacement. */
export const SAMPLE_ACCENTS = [
  { id: "pale-yellow", name: "Pale yellow", hex: "#fff3a0" },
  { id: "dark-navy", name: "Dark navy", hex: "#0b1f4b" },
  { id: "mid-red", name: "Mid red", hex: "#e53935" },
] as const;

export function AccentDemo() {
  const words = ACCENT_WORDS_EN;
  return (
    <>
      <AccentPicker id="accent-demo" words={words} />

      <section aria-labelledby="accent-samples">
        <h2 id="accent-samples">Three colours that are hard on purpose</h2>
        <p className="muted">
          Each is measured against the page, the panel and the text of all {ALL_LOOKS.length} looks at once, light and dark, and the worst of them decides. Where the colour you pick cannot do a role&apos;s job, a deeper or lighter tone of the
          same hue stands in for it, and the line says so, with the number.
        </p>
        {SAMPLE_ACCENTS.map((sample) => {
          const audit = accentAudit(sample.hex);
          const looks = lookSentences(sample.hex, words);
          return (
            <article key={sample.id} className="panel accent-sample" aria-labelledby={`accent-${sample.id}`}>
              <h3 id={`accent-${sample.id}`}>
                {sample.name} <span className="num">{sample.hex}</span>
              </h3>
              <div className="accent-sides">
                {SIDES.map((side) => (
                  <div key={side} className="accent-side">
                    <AccentPreview accent={sample.hex} side={side} words={words} />
                    <AccentLines roles={audit[side]} words={words} />
                  </div>
                ))}
              </div>
              <details>
                <summary>{words.looksTitle}</summary>
                <div className="accent-looks">
                  {[looks.slice(0, 3), looks.slice(3)].map((group, i) => (
                    <ul key={i} className="accent-lines">
                      {group.map((line) => (
                        <li key={line.look}>{line.text}</li>
                      ))}
                    </ul>
                  ))}
                </div>
              </details>
            </article>
          );
        })}
      </section>
    </>
  );
}
