"use client";

// THE MERCHANT'S PICTURES: a place to drop them (or press to choose them), the pictures already there, a description for each, and one Publish that will
// not run until every picture is described. The rules (which files, how big, how many, what counts as a description) are lib/upload.ts. A picture is
// read in the browser and shown from the browser's own memory (a blob address): nothing is sent anywhere by this page. Nothing is saved either (the
// sample): the page says so when Publish answers, and an app passes its own save.

import { useEffect, useRef, useState, type DragEvent } from "react";
import { SAMPLE_PICTURES, type Scene } from "../../lib/sample";
import { MAX_FILES, checkFile, describes, readiness, sizeWords } from "../../lib/upload";
import { ActionButton } from "../action-button";
import { Icon } from "../icons";
import { useAction } from "../use-action";
import { Picture } from "./picture";
import { SampleArt } from "./sample-art";

type Item = { id: string; name: string; size: number; alt: string; url: string | null; scene: Scene | null };

const START: Item[] = SAMPLE_PICTURES.slice(0, 3).map((p, i) => ({ id: `s${i}`, name: `${p.id}.svg`, size: 0, alt: p.alt, url: null, scene: p.id }));

export function MediaLibrary() {
  const [items, setItems] = useState<Item[]>(START);
  const [notes, setNotes] = useState<string[]>([]);
  const [over, setOver] = useState(false);
  const urls = useRef<string[]>([]);
  const counter = useRef(0);
  const action = useAction();
  const ready = readiness(items);

  useEffect(() => () => urls.current.forEach((u) => URL.revokeObjectURL(u)), []);

  function take(files: FileList | File[]) {
    const said: string[] = [];
    const added: Item[] = [];
    for (const file of Array.from(files)) {
      const check = checkFile(file, items.length + added.length);
      if (!check.ok) {
        said.push(check.reason);
        continue;
      }
      const url = URL.createObjectURL(file);
      urls.current.push(url);
      counter.current += 1;
      added.push({ id: `u${counter.current}`, name: file.name, size: file.size, alt: "", url, scene: null });
    }
    setNotes(said);
    if (added.length > 0) setItems((previous) => [...added, ...previous]);
  }

  function drop(event: DragEvent<HTMLLabelElement>) {
    event.preventDefault();
    setOver(false);
    take(event.dataTransfer.files);
  }

  function remove(id: string) {
    setItems((previous) => {
      const gone = previous.find((i) => i.id === id);
      if (gone?.url) URL.revokeObjectURL(gone.url);
      return previous.filter((i) => i.id !== id);
    });
  }

  return (
    <>
      <label
        className="dropzone"
        data-over={over ? "true" : undefined}
        onDragOver={(event) => {
          event.preventDefault();
          setOver(true);
        }}
        onDragLeave={() => setOver(false)}
        onDrop={drop}
      >
        <span className="tile">
          <Icon name="image" size={22} />
        </span>
        <strong>Drop pictures here, or press to choose them</strong>
        <span className="muted">JPEG, PNG, WebP or AVIF, up to 5 MB each, {MAX_FILES} at a time. They stay in this tab until you publish.</span>
        <input type="file" accept="image/jpeg,image/png,image/webp,image/avif" multiple onChange={(event) => { if (event.target.files) take(event.target.files); event.target.value = ""; }} />
      </label>
      {notes.length > 0 && (
        <ul className="notice bad" role="alert">
          {notes.map((n) => (
            <li key={n}>{n}</li>
          ))}
        </ul>
      )}
      <ul className="media-grid" aria-label="Pictures">
        {items.map((item) => (
          <li key={item.id} className="media-card">
            <Picture alt={item.alt.trim() || "Not described yet"} ratio="4/3" src={item.url} caption={item.size > 0 ? `${item.name} · ${sizeWords(item.size)}` : item.name}>
              {item.scene && <SampleArt scene={item.scene} />}
            </Picture>
            <div className="field">
              <label htmlFor={`alt-${item.id}`}>Describe this picture</label>
              <input id={`alt-${item.id}`} value={item.alt} aria-invalid={describes(item.alt, item.name) ? undefined : true} placeholder="What is in it, for someone who cannot see it" onChange={(event) => setItems((previous) => previous.map((i) => (i.id === item.id ? { ...i, alt: event.target.value } : i)))} />
              <p className="hint" data-kind={describes(item.alt, item.name) ? "ok" : "warn"}>
                {describes(item.alt, item.name) ? "Described." : "Needed before it can be published: a few words about what is in it, not its file name."}
              </p>
            </div>
            <button type="button" className="ghost" onClick={() => remove(item.id)} aria-label={`Remove ${item.name}`}>
              <Icon name="close" size={16} />
              Remove
            </button>
          </li>
        ))}
      </ul>
      <div className="media-publish">
        <ActionButton
          primary
          state={action.state}
          idle="Publish pictures"
          busy="Publishing…"
          done="Published"
          error="Describe every picture"
          disabled={!ready.ready && action.state === "idle"}
          onClick={() =>
            void action.run(async () => {
              if (!ready.ready) throw new Error("Every picture needs a description before it can be published.");
              return "This is a sample, so nothing was saved. The pictures stay in this tab.";
            })
          }
        />
        <p className="hint" data-kind={action.failed ? "error" : undefined} role="status">
          {action.message ?? (ready.missing > 0 ? `${ready.missing} picture${ready.missing === 1 ? " needs" : "s need"} a description first.` : items.length === 0 ? "Add a picture to publish." : "")}
        </p>
      </div>
    </>
  );
}
