"use client";

// THE DEMOS OF FLOW AND FEEDBACK: tabs, steps and a menu (how a person moves around a few things), and a banner, a toast and a dialog (how the page tells them
// something). Each is shown working, with its keyboard, and in the state that is easiest to get wrong (a wrong value, a closed menu, too many notices at once).

import { useState } from "react";
import { Banner, type BannerTone } from "../banner";
import { Dialog } from "../dialog";
import { ActionMenu } from "../menu";
import { Steps } from "../steps";
import { Tabs } from "../tabs";
import { ToastProvider, useToast } from "../toast";

const Cell = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <div className="demo-cell">
    <h3>{title}</h3>
    {children}
  </div>
);

export function TabsDemo() {
  return (
    <>
      <section className="panel" aria-labelledby="tb-one">
        <h2 id="tb-one">Five at the most, one place in the tab order</h2>
        <p className="muted">Tab goes into the row once. The arrow keys, Home and End move between the tabs, and the panel under them changes with them. More than five is a menu or another page.</p>
        <Tabs
          label="Sales report"
          tabs={[
            {
              id: "day",
              label: "Day",
              panel: (
                <dl className="facts">
                  <dt>Payments</dt>
                  <dd>4</dd>
                  <dt>Taken</dt>
                  <dd className="num">$212.00</dd>
                  <dt>You receive</dt>
                  <dd className="num">$209.88</dd>
                </dl>
              ),
            },
            {
              id: "week",
              label: "Week",
              panel: (
                <dl className="facts">
                  <dt>Payments</dt>
                  <dd>26</dd>
                  <dt>Taken</dt>
                  <dd className="num">$1,944.20</dd>
                  <dt>You receive</dt>
                  <dd className="num">$1,924.76</dd>
                </dl>
              ),
            },
            {
              id: "month",
              label: "Month",
              panel: (
                <dl className="facts">
                  <dt>Payments</dt>
                  <dd>103</dd>
                  <dt>Taken</dt>
                  <dd className="num">$7,480.50</dd>
                  <dt>You receive</dt>
                  <dd className="num">$7,405.70</dd>
                </dl>
              ),
            },
          ]}
        />
      </section>
    </>
  );
}

const BOOKING = ["Service", "Time", "Details", "Pay"] as const;

export function StepsDemo() {
  const [at, setAt] = useState(1);
  return (
    <>
      <section className="panel" aria-labelledby="st-live">
        <h2 id="st-live">Where you are, in words and in the picture</h2>
        <p className="muted">The sentence above the list says the same as the list, so the picture is never the only way to know. The ones before are checked; the one you are on is marked as the current step.</p>
        <Steps steps={BOOKING} current={at} />
        <div className="demo-actions">
          <button type="button" className="ghost" disabled={at === 0} onClick={() => setAt((n) => Math.max(0, n - 1))}>
            Back
          </button>
          <button type="button" disabled={at === BOOKING.length - 1} onClick={() => setAt((n) => Math.min(BOOKING.length - 1, n + 1))}>
            Next
          </button>
        </div>
      </section>
      <div className="demo-grid">
        <Cell title="The first step">
          <Steps steps={BOOKING} current={0} />
        </Cell>
        <Cell title="The last step">
          <Steps steps={BOOKING} current={BOOKING.length - 1} />
        </Cell>
      </div>
    </>
  );
}

export function MenuDemo() {
  const [chosen, setChosen] = useState<string | null>(null);
  const pick = (what: string) => () => setChosen(what);
  return (
    <section className="panel" aria-labelledby="mn-one">
      <h2 id="mn-one">A few things you can do to one thing</h2>
      <p className="muted">
        It opens on the browser&apos;s own popover, so Escape and a press outside close it. The first item has the focus when it opens, the arrow keys move between the items, and the one you choose runs and the menu closes. A
        menu is for actions; places to go are links.
      </p>
      <div className="demo-actions">
        <ActionMenu
          label="Order actions"
          items={[
            { id: "packed", label: "Mark as packed", onSelect: pick("Mark as packed") },
            { id: "label", label: "Print the label", onSelect: pick("Print the label") },
            { id: "message", label: "Message the customer", onSelect: pick("Message the customer") },
            { id: "cancel", label: "Cancel the order", onSelect: pick("Cancel the order") },
          ]}
        />
      </div>
      <p className="hint" role="status">
        {chosen ? `You chose: ${chosen}.` : "Nothing chosen yet."}
      </p>
    </section>
  );
}

const TONES: { tone: BannerTone; title: string; text: string }[] = [
  { tone: "info", title: "Your hours changed", text: "Customers see the new hours the next time they open the calendar." },
  { tone: "ok", title: "Saved", text: "Your changes are live." },
  { tone: "warn", title: "The price is 5 hours old", text: "It is shown with its age until a fresh one arrives." },
  { tone: "bad", title: "That payment did not go through", text: "Nothing was charged. Check the wallet and try again." },
];

export function BannerDemo() {
  const [shown, setShown] = useState(true);
  return (
    <>
      <section className="panel" aria-labelledby="bn-tones">
        <h2 id="bn-tones">Four tones, each with its own mark</h2>
        <p className="muted">The mark and the title say what kind it is, so colour is never the only signal. A problem is announced at once; the others wait for a pause.</p>
        <div className="stack">
          {TONES.map((t) => (
            <Banner key={t.tone} tone={t.tone} title={t.title}>
              {t.text}
            </Banner>
          ))}
        </div>
      </section>
      <section className="panel" aria-labelledby="bn-close">
        <h2 id="bn-close">One that can be dismissed</h2>
        {shown ? (
          <Banner tone="info" onDismiss={() => setShown(false)}>
            A notice with no title, and a way to put it away.
          </Banner>
        ) : (
          <div className="demo-actions">
            <button type="button" onClick={() => setShown(true)}>
              Show it again
            </button>
          </div>
        )}
      </section>
    </>
  );
}

function ToastButtons() {
  const toast = useToast();
  return (
    <div className="demo-actions">
      <button type="button" onClick={() => toast.show("Saved.", "ok")}>
        Show &ldquo;Saved&rdquo;
      </button>
      <button type="button" onClick={() => toast.show("Your hours changed. Customers see them from now on.", "info")}>
        Show a note
      </button>
      <button type="button" onClick={() => toast.show("That did not save. Check your connection and try again.", "bad")}>
        Show a problem
      </button>
    </div>
  );
}

export function ToastDemo() {
  return (
    <ToastProvider>
      <section className="panel" aria-labelledby="ts-one">
        <h2 id="ts-one">A result the person did not wait on</h2>
        <p className="muted">
          It appears in the corner and is announced politely (a problem at once). It stays long enough to read twice, longer for a problem, and the timer stops while the pointer or the keyboard is on it. Never more than
          three at once: press the buttons four times and the oldest goes first.
        </p>
        <ToastButtons />
      </section>
    </ToastProvider>
  );
}

export function DialogDemo() {
  const [ask, setAsk] = useState(false);
  const [side, setSide] = useState(false);
  const [said, setSaid] = useState("");
  return (
    <>
      <section className="panel" aria-labelledby="dg-ask">
        <h2 id="dg-ask">A question that needs an answer</h2>
        <p className="muted">A real dialog, opened by the browser: the page behind it cannot be reached, focus goes in and comes back to the button, Escape closes it, and so does a press on the dark area.</p>
        <div className="demo-actions">
          <button type="button" onClick={() => setAsk(true)}>
            Remove a picture
          </button>
        </div>
        <p className="hint" role="status">
          {said}
        </p>
        <Dialog open={ask} onClose={() => setAsk(false)} title="Remove this picture?">
          <p>It will no longer show on your page. You can add it again later.</p>
          <div className="demo-actions">
            <button
              type="button"
              onClick={() => {
                setAsk(false);
                setSaid("Kept. Nothing was removed.");
              }}
            >
              Keep it
            </button>
            <button
              type="button"
              onClick={() => {
                setAsk(false);
                setSaid("Removed. This is a sample, so nothing really was.");
              }}
            >
              Remove the picture
            </button>
          </div>
        </Dialog>
      </section>
      <section className="panel" aria-labelledby="dg-side">
        <h2 id="dg-side">The details of one thing</h2>
        <p className="muted">The same dialog held to the right edge, as tall as the screen. It is for looking at one thing without leaving the list; a question is a dialog in the middle.</p>
        <div className="demo-actions">
          <button type="button" onClick={() => setSide(true)}>
            Open the order
          </button>
        </div>
        <Dialog open={side} onClose={() => setSide(false)} title="Order A-1040" side>
          <dl className="facts">
            <dt>Customer</dt>
            <dd>Sample customer</dd>
            <dt>Items</dt>
            <dd>2 haircuts, 1 beard trim</dd>
            <dt>Total</dt>
            <dd className="num">$58.00</dd>
            <dt>Where it is</dt>
            <dd>Packed, waiting for the courier</dd>
          </dl>
        </Dialog>
      </section>
    </>
  );
}
