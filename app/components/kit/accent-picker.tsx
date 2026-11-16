"use client";

// THE PICKER FOR A BUSINESS'S COLOUR. A labelled box to type a colour in (#rrggbb or #rgb) beside the browser's own colour chooser, a live preview of what the page will look like in light and in dark, and a
// line for each of the four roles in each mode saying in words whether the colour was kept or a deeper or lighter tone of the same hue stands in for it, and what it measures. It is a client part
// because it holds what is typed; every RULE it follows (what is a colour, what is handed to the app and when, which value the chooser shows, what each line says) is a pure function in lib/accent.ts with its own tests: this file only calls
// pickerStep on each edit and pickerCommit when the person leaves the box or presses Enter. A colour half typed is never handed over, and is not called an error while it is still being typed.
//
// What it keeps to. Nothing typed is shown back or written into a style: the box is read by parseAccent, and the preview is the BrandAccent roles of the computed #rrggbb. A box with something that is
// not a colour says so in words and hands nothing to the app, and the chooser keeps the last colour that was one. The picker saves nothing and sends nothing: `onChange` hands the app the colour (or null,
// when the box was emptied) and the app decides what to keep. The state of each line is said in words ("Passes" or "Adjusted") with a mark, never by colour alone. Two pickers on one page keep
// their own ids.

import { useId, useState } from "react";
import { ACCENT_MAX_CHARS, ACCENT_WORDS_EN, DEFAULT_PICK, SIDES, accentFromText, nativeColourValue, parseAccent, pickerCommit, pickerStep, roleSentences, type AccentRoles, type AccentWords, type PickerState } from "../../lib/accent";
import { Icon } from "../icons";
import { AccentPreview } from "./brand-accent";

export type AccentPickerProps = {
  /** Names this picker's own ids: two pickers on one page must not share the ids their labels and hints hang from. */
  id?: string;
  /** The colour to start with (`#rgb` or `#rrggbb`), or none. */
  value?: string | null;
  /** Called with the colour when the box holds one, and with null when it is emptied. Not called while the box holds something that is not a colour. */
  onChange?: (accent: string | null) => void;
  words?: AccentWords;
};

export function AccentPicker({ id, value = null, onChange, words = ACCENT_WORDS_EN }: AccentPickerProps) {
  const auto = useId();
  const start = parseAccent(value);
  const [state, setState] = useState<PickerState>({ text: start.ok ? start.hex : "", lastGood: start.ok ? start.hex : DEFAULT_PICK });

  const edit = (next: string) => {
    const step = pickerStep(state, next);
    setState({ text: step.text, lastGood: step.lastGood });
    if (step.handed !== undefined) onChange?.(step.handed);
  };
  const done = () => {
    const handed = pickerCommit(state);
    if (handed !== undefined) onChange?.(handed);
  };

  return <AccentPickerView id={id ?? auto} text={state.text} lastGood={state.lastGood} onText={edit} onDone={done} words={words} />;
}

export type AccentPickerViewProps = {
  id: string;
  /** What the box holds. */
  text: string;
  /** The last colour the box held that was one: what the browser's chooser shows while the text is not a colour. */
  lastGood: string;
  onText: (next: string) => void;
  /** The person left the box or pressed Enter: the moment a colour they finished (even a three-digit one) is handed over. */
  onDone?: () => void;
  words?: AccentWords;
};

/** The picker for a given state of its box: no state of its own, so every state it can be in (empty, wrong, a colour) can be drawn and read from markup. */
export function AccentPickerView({ id: base, text, lastGood, onText, onDone, words = ACCENT_WORDS_EN }: AccentPickerViewProps) {
  const choice = accentFromText(text);
  const hint = choice.kind === "wrong" ? words.wrong : choice.kind === "empty" ? words.empty : choice.kind === "typing" ? words.typing : words.boxHint;
  return (
    <section className="accent-picker panel" aria-labelledby={`${base}-title`}>
      <h2 id={`${base}-title`}>{words.title}</h2>
      <div className="field">
        <label htmlFor={`${base}-box`}>{words.boxLabel}</label>
        <div className="accent-pick">
          <input
            id={`${base}-box`}
            type="text"
            inputMode="text"
            autoComplete="off"
            autoCapitalize="none"
            spellCheck={false}
            maxLength={ACCENT_MAX_CHARS}
            placeholder={words.boxPlaceholder}
            dir="ltr"
            value={text}
            aria-invalid={choice.kind === "wrong" ? true : undefined}
            aria-describedby={`${base}-hint`}
            onChange={(event) => onText(event.target.value)}
            onBlur={() => onDone?.()}
            onKeyDown={(event) => {
              if (event.key === "Enter") onDone?.();
            }}
          />
          <label className="accent-native" htmlFor={`${base}-native`}>
            <span>{words.pickLabel}</span>
            <input id={`${base}-native`} type="color" value={nativeColourValue(choice, lastGood)} onChange={(event) => onText(event.target.value)} />
          </label>
        </div>
        <p id={`${base}-hint`} className="hint" role="status" data-kind={choice.kind === "wrong" ? "error" : undefined}>
          {hint}
        </p>
      </div>

      {choice.kind === "ok" ? (
        <div className="accent-sides">
          {SIDES.map((side) => {
            const roles = choice.audit[side];
            return (
              <div key={side} className="accent-side">
                <AccentPreview accent={choice.hex} side={side} words={words} />
                <AccentLines roles={roles} words={words} />
              </div>
            );
          })}
        </div>
      ) : (
        <AccentPreview accent={null} words={words} />
      )}
    </section>
  );
}

/** The four lines of one mode: a mark in words (Passes, Adjusted, or No minimum for the edge, which has no check) and the sentence with its number. Never colour alone. */
export function AccentLines({ roles, words = ACCENT_WORDS_EN }: { roles: AccentRoles; words?: AccentWords }) {
  return (
    <ul className="accent-lines">
      {roleSentences(roles, words).map((line) => (
        <li key={line.id} data-replaced={line.replaced ? "true" : undefined}>
          <span className="chip" data-state={line.state === "changed" ? "unknown" : line.state === "none" ? "neutral" : "ok"}>
            <Icon name={line.state === "changed" ? "alert" : line.state === "none" ? "info" : "check"} size={14} />
            {line.state === "changed" ? words.badgeChanged : line.state === "none" ? words.badgeNone : words.badgePass}
          </span>
          <span>{line.text}</span>
        </li>
      ))}
    </ul>
  );
}
