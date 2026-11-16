"use client";

// THE ROW UNDER A CODE THAT LETS A BUSINESS TAKE IT AWAY, in two groups so that no decision offers more than three choices. THE CODE: Download SVG (the page's one primary action, unless the page gives it up
// with `primary={false}`: a page that shows two codes has one primary, not two), Save picture (a PNG) and Show full screen (to hold up to a customer's phone). THE CARD: Print the card (the business's
// name over the code on one page-shaped sheet) and Download the card (the same sheet as a file for a print shop). It is a client part because pressing them makes a file in the visitor's own
// browser, opens a dialog and asks the browser to print. Everything it makes is made HERE, from the squares of the code (lib/qr.ts), and nothing is requested from anywhere:
//
//   - A file is a Blob handed to an a[download], and its address is given up again at once. A PNG is painted square by square on a canvas with fillRect and saved with toBlob; the SVG is never loaded
//     into an image (the gate refuses new Image( and <img, and finds this file by what it does).
//   - No colour is written here or in lib/qr.ts. Dark and light are the two fixed tokens --qr-dark and --qr-light, read as the browser resolves them at the moment of pressing (the way
//     components/kit/promote.tsx reads its theme), so a file is black on white exactly as the code on the page is, in every look and both colour schemes.
//   - Show full screen is the kit's own Dialog (a real <dialog>: Escape closes it, focus comes back to the button that opened it) with the code on a light ground as big as the screen allows.
//   - Print the card puts the card on the page, hidden, and marks it as the one to print; the stylesheet's print rules (app/globals.css, ".qr-print-card") then show that card alone and nothing else. WHEN
//     it may print is not decided here but by lib/qr.ts qrPrintStep (tested there): never without a card, never while another card is marked (the page's own mark is the one thing every row can see, so
//     a second row cannot mark a second card), and the mark always comes off (afterprint, QR_PRINT_FALLBACK_MS, or the row leaving the page).
//   - A text too long to be a code gets no row: Qr (components/kit/qr.tsx) already says why, and there is nothing to take away.
//
// It says in words what happened: "handed to your browser" is as much as this page can know, because whether the person keeps a file is the browser's.

import { useEffect, useId, useMemo, useRef, useState } from "react";
import { QR_PRINT_FALLBACK_MS, QR_QUIET_ZONE, encodeQr, qrCardLayout, qrCardLine, qrCardSvg, qrFileName, qrPalette, qrPath, qrPicturePlan, qrPrintStep, qrSvgFile, type QrEcc, type QrKind } from "../../lib/qr";
import { Icon } from "../icons";
import { Dialog } from "./dialog";

export type QrActionsWords = {
  download: string;
  picture: string;
  full: string;
  print: string;
  card: string;
  handed: string;
  failed: string;
  shortened: string;
  printing: string;
  busy: string;
  noCard: string;
  groupCode: string;
  groupCard: string;
  fullTitle: string;
  preview: string;
};

export const QR_ACTIONS_WORDS_EN: QrActionsWords = {
  download: "Download SVG",
  picture: "Save picture",
  full: "Show full screen",
  print: "Print the card",
  card: "Download the card",
  handed: "Your browser has the file {name}. It is yours to keep, and this page sent nothing.",
  failed: "That did not work: {reason}",
  shortened: "The name is longer than the card holds, so it ends in “…”. A shorter name prints whole.",
  printing: "Opening your browser's print window with the card alone on the page.",
  busy: "A card is already being printed. Press again when its print window has closed.",
  noCard: "There is no card to print.",
  groupCode: "The code",
  groupCard: "The card",
  fullTitle: "Scan this code",
  preview: "The card as it will print",
};

export const QR_ACTIONS_WORDS_ES: QrActionsWords = {
  download: "Descargar SVG",
  picture: "Guardar imagen",
  full: "Mostrar en pantalla completa",
  print: "Imprimir la tarjeta",
  card: "Descargar la tarjeta",
  handed: "Tu navegador tiene el archivo {name}. Es tuyo, y esta página no envió nada.",
  failed: "No funcionó: {reason}",
  shortened: "El nombre es más largo de lo que cabe en la tarjeta, así que termina en «…». Un nombre más corto se imprime completo.",
  printing: "Abriendo la ventana de impresión de tu navegador con la tarjeta sola en la página.",
  busy: "Ya se está imprimiendo una tarjeta. Pulsa de nuevo cuando se cierre su ventana de impresión.",
  noCard: "No hay tarjeta para imprimir.",
  groupCode: "El código",
  groupCard: "La tarjeta",
  fullTitle: "Escanea este código",
  preview: "La tarjeta como se imprimirá",
};

/** The words in a language: Spanish, else English. */
export const qrActionsWords = (locale: string): QrActionsWords => (locale === "es" ? QR_ACTIONS_WORDS_ES : QR_ACTIONS_WORDS_EN);

/** The two colours of a code as the browser resolves the fixed tokens now: a hidden probe is given each token as its colour and asked what colour it came out. */
function readQrColours(host: HTMLElement): { dark: string; light: string } {
  const probe = document.createElement("span");
  probe.style.position = "absolute";
  probe.style.visibility = "hidden";
  probe.style.pointerEvents = "none";
  host.appendChild(probe);
  probe.style.color = "var(--qr-dark)";
  probe.style.backgroundColor = "var(--qr-light)";
  const style = getComputedStyle(probe);
  const colours = { dark: style.color, light: style.backgroundColor };
  probe.remove();
  return colours;
}

/** Hand a file to the browser to keep: a Blob, an address for it that only this page can use, one click on a link that downloads, and the address given up again. Nothing is requested. */
function keep(blob: Blob, name: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 2000);
}

export type QrActionsProps = {
  /** This row's own name on the page: two rows on one page must not share a label or an id. */
  id: string;
  /** The exact text the code holds (already carrying the scan mark, if it is to: lib/qr.ts withScanMark). */
  value: string;
  /** What the code is, in words ("Booking code for Fade and Blade"): the title of a file and what a screen reader says about it. */
  label: string;
  /** The business's name, printed over the code on the card. */
  name: string;
  /** The business's slug: the files are named from it. */
  slug: string;
  /** What the code is for: it names the files and decides the line under the code on the card. */
  kind: QrKind;
  ecc?: QrEcc;
  locale?: string;
  /** Whether the card's words run right to left. */
  rtl?: boolean;
  /** Show the card on the page as well, as a picture of what will print (a card that is only to be printed stays out of sight until it is). */
  preview?: boolean;
  /** Whether Download SVG is the page's one primary action. Default yes; a page that shows more than one code gives it to one row and passes false for the others. */
  primary?: boolean;
  words?: QrActionsWords;
};

/** The id of the one card on the page that is marked for printing, or null: the page's own mark, which every row can read. */
function markedCardId(): string | null {
  return document.querySelector('.qr-print-card[data-printing="true"]')?.id ?? null;
}

export function QrActions({ id, value, label, name, slug, kind, ecc = "M", locale = "en", rtl = false, preview = false, primary = true, words = qrActionsWords(locale) }: QrActionsProps) {
  const code = useMemo(() => encodeQr(value, { ecc }), [value, ecc]);
  const [full, setFull] = useState(false);
  const [printing, setPrinting] = useState(false);
  const [note, setNote] = useState<{ kind: "ok" | "error"; text: string } | null>(null);
  const fullButton = useRef<HTMLButtonElement>(null);
  const rowId = useId();
  const root = `${id}-${rowId.replace(/:/g, "")}`;
  const cardId = `${root}-card`;
  const line = qrCardLine(kind, locale);
  const card = useMemo(() => qrCardLayout({ name, line, rtl }), [name, line, rtl]);

  // The card is printed in the window the person's browser opens. afterprint says the window is closed, and a browser that never says it has the mark taken off after QR_PRINT_FALLBACK_MS, so a later
  // print of the page by hand is never the card alone. Leaving the page takes the mark off too. What each of these does to the mark is qrPrintStep's (lib/qr.ts), which is tested.
  useEffect(() => {
    if (!printing) return;
    const release = (event: Parameters<typeof qrPrintStep>[1]) => setPrinting(qrPrintStep({ marked: cardId }, event).state.marked !== null);
    const done = () => release({ type: "afterprint" });
    const timer = setTimeout(() => release({ type: "timeout", id: cardId }), QR_PRINT_FALLBACK_MS);
    window.addEventListener("afterprint", done, { once: true });
    window.print();
    return () => {
      clearTimeout(timer);
      window.removeEventListener("afterprint", done);
      release({ type: "leave", id: cardId });
    };
  }, [printing, cardId]);

  if (!code.ok) return null;
  const modules = code.modules;
  const side = code.size + 2 * QR_QUIET_ZONE;

  const colours = (): { dark: string; light: string } => readQrColours(fullButton.current?.parentElement ?? document.body);
  const fail = (reason: string) => setNote({ kind: "error", text: words.failed.replace("{reason}", reason) });
  const handed = (file: string) => setNote({ kind: "ok", text: words.handed.replace("{name}", file) });

  function downloadSvg() {
    const made = qrSvgFile(modules, { title: label, ...colours() });
    if (!made.ok) return fail(made.reason);
    const file = qrFileName(slug, kind, "svg");
    keep(new Blob([made.svg], { type: "image/svg+xml" }), file);
    handed(file);
  }

  function savePicture() {
    const plan = qrPicturePlan(modules);
    if (!plan) return fail("there is no code to save.");
    const palette = qrPalette(colours());
    if (!palette.ok) return fail(palette.reason);
    const canvas = document.createElement("canvas");
    canvas.width = plan.side;
    canvas.height = plan.side;
    const ctx = canvas.getContext("2d");
    if (!ctx) return fail("this browser cannot draw the picture.");
    ctx.fillStyle = palette.light;
    ctx.fillRect(0, 0, plan.side, plan.side);
    ctx.fillStyle = palette.dark;
    for (const run of plan.runs) ctx.fillRect(run.x * plan.cell, run.y * plan.cell, run.w * plan.cell, plan.cell);
    canvas.toBlob((blob) => {
      if (!blob) return fail("this browser could not make the picture.");
      const file = qrFileName(slug, kind, "png");
      keep(blob, file);
      handed(file);
    }, "image/png");
  }

  function downloadCard() {
    const made = qrCardSvg(modules, { name, line, title: label, rtl, ...colours() });
    if (!made.ok) return fail(made.reason);
    const file = qrFileName(slug, kind, "card");
    keep(new Blob([made.svg], { type: "image/svg+xml" }), file);
    handed(file);
  }

  function printCard() {
    const step = qrPrintStep({ marked: markedCardId() }, { type: "press", id: cardId, hasCard: card.ok });
    if (step.refused === "no-card") return fail(card.ok ? words.noCard : card.reason);
    if (step.refused === "busy") return setNote({ kind: "ok", text: words.busy });
    setNote({ kind: "ok", text: words.printing });
    setPrinting(true);
  }

  return (
    <div className="qr-actions">
      <div className="qr-action-row" role="group" aria-label={`${words.groupCode}: ${label}`}>
        <button type="button" data-primary={primary ? "true" : "false"} onClick={downloadSvg}>
          <Icon name="download" size={18} />
          {words.download}
        </button>
        <button type="button" onClick={savePicture}>
          <Icon name="image" size={18} />
          {words.picture}
        </button>
        <button ref={fullButton} type="button" aria-haspopup="dialog" onClick={() => setFull(true)}>
          <Icon name="qr" size={18} />
          {words.full}
        </button>
      </div>
      <div className="qr-action-row" role="group" aria-label={`${words.groupCard}: ${label}`}>
        <button type="button" onClick={printCard}>
          <Icon name="print" size={18} />
          {words.print}
        </button>
        <button type="button" onClick={downloadCard}>
          <Icon name="download" size={18} />
          {words.card}
        </button>
      </div>
      {card.ok && card.layout.shortened && (
        <p className="hint" data-kind="warn">
          {words.shortened}
        </p>
      )}
      <p role="status" aria-live="polite" className="hint" data-kind={note?.kind === "error" ? "error" : undefined}>
        {note?.text ?? ""}
      </p>

      <Dialog
        open={full}
        title={words.fullTitle}
        onClose={() => {
          setFull(false);
          fullButton.current?.focus();
        }}
      >
        <div className="qr-full">
          <svg className="qr-code qr-full-code" viewBox={`0 0 ${side} ${side}`} role="img" aria-label={`QR code: ${label}`} focusable="false" shapeRendering="crispEdges">
            <rect className="qr-light" width={side} height={side} />
            <path className="qr-dark" d={qrPath(modules)} />
          </svg>
        </div>
      </Dialog>

      {card.ok && (
        <div className="qr-print-card" data-printing={printing ? "true" : "false"} data-preview={preview ? "true" : undefined} aria-hidden={preview ? undefined : "true"} id={cardId}>
          <svg viewBox={`0 0 ${card.layout.width} ${card.layout.height}`} focusable="false" role={preview ? "img" : undefined} aria-label={preview ? `${words.preview}: ${label}` : undefined} fontFamily="system-ui, -apple-system, Segoe UI, Roboto, Arial, sans-serif" direction={card.layout.rtl ? "rtl" : "ltr"}>
            <rect className="qr-light" width={card.layout.width} height={card.layout.height} />
            {card.layout.name.map((t, i) => (
              <text key={i} className="qr-dark" x={t.x} y={t.y} fontSize={t.size} fontWeight={700} textAnchor="middle">
                {t.text}
              </text>
            ))}
            <svg x={card.layout.code.x} y={card.layout.code.y} width={card.layout.code.size} height={card.layout.code.size} viewBox={`0 0 ${side} ${side}`} shapeRendering="crispEdges">
              <rect className="qr-light" width={side} height={side} />
              <path className="qr-dark" d={qrPath(modules)} />
            </svg>
            <text className="qr-dark" x={card.layout.line.x} y={card.layout.line.y} fontSize={card.layout.line.size} fontWeight={600} textAnchor="middle">
              {card.layout.line.text}
            </text>
          </svg>
        </div>
      )}
    </div>
  );
}
