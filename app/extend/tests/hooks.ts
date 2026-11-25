// A COMPONENT, MOUNTED AND UNMOUNTED, WITH NO DOM (sixth review of G-D4, 2026-11-24): the app has no DOM library and may not add one, so a
// component that keeps state across a mount (the draw page's send lock, the badge panel's held claim) is run here as React runs it: its own
// function called with a small hooks dispatcher (useState, useRef, useMemo, useCallback, useEffect), its effects run after each render when
// their deps change, a state change rendering it again, and unmount running every cleanup. What it returns is the element tree React would
// draw; `html()` draws that tree with the server renderer (its children have no effects to run). Nothing here is a mock of our code: the
// component, its hooks and its effects are the real ones.

import * as React from "react";
import { renderToStaticMarkup } from "./helpers";

type Internals = { H: unknown };
const internals = (React as unknown as { __CLIENT_INTERNALS_DO_NOT_USE_OR_WARN_USERS_THEY_CANNOT_UPGRADE: Internals }).__CLIENT_INTERNALS_DO_NOT_USE_OR_WARN_USERS_THEY_CANNOT_UPGRADE;

type El = { type: unknown; props: Record<string, unknown> & { children?: unknown } };
const isEl = (x: unknown): x is El => typeof x === "object" && x !== null && "type" in x && "props" in x;

/** Every element in a tree (not into function components, which are drawn by `html()`), depth first. */
export function elements(node: unknown, out: El[] = []): El[] {
  if (Array.isArray(node)) for (const n of node) elements(n, out);
  else if (isEl(node)) {
    out.push(node);
    elements(node.props.children, out);
  }
  return out;
}
/** The text of an element's children. */
export const textOf = (node: unknown): string =>
  Array.isArray(node) ? node.map(textOf).join("") : isEl(node) ? textOf(node.props.children) : typeof node === "string" || typeof node === "number" ? String(node) : "";

export function mount<P extends object>(component: (props: P) => unknown, props: P) {
  const slots: unknown[] = [];
  let at = 0;
  let alive = true;
  let tree: unknown = null;
  let renders = 0;
  let queued = false;
  let pending: { k: number; fn: () => unknown; deps: readonly unknown[] | undefined }[] = [];
  const changed = (a: readonly unknown[] | undefined, b: readonly unknown[] | undefined) => !a || !b || a.length !== b.length || a.some((x, i) => !Object.is(x, b[i]));
  const schedule = () => {
    if (queued || !alive) return;
    queued = true;
    queueMicrotask(() => {
      queued = false;
      if (alive) render();
    });
  };
  type Effect = { deps: readonly unknown[] | undefined; cleanup?: () => void; ran: boolean };
  const dispatcher = {
    useState<T>(init: T | (() => T)) {
      const k = at++;
      if (slots[k] === undefined) {
        const slot = {
          v: typeof init === "function" ? (init as () => T)() : init,
          set: (u: T | ((p: T) => T)) => {
            if (!alive) return;
            const next = typeof u === "function" ? (u as (p: T) => T)(slot.v) : u;
            if (Object.is(next, slot.v)) return;
            slot.v = next;
            schedule();
          },
        };
        slots[k] = slot;
      }
      const s = slots[k] as { v: T; set: (u: T | ((p: T) => T)) => void };
      return [s.v, s.set];
    },
    useRef<T>(init: T) {
      const k = at++;
      if (slots[k] === undefined) slots[k] = { current: init };
      return slots[k];
    },
    useMemo<T>(f: () => T, deps: readonly unknown[] | undefined) {
      const k = at++;
      const s = slots[k] as { v: T; deps: readonly unknown[] | undefined } | undefined;
      if (!s || changed(s.deps, deps)) slots[k] = { v: f(), deps };
      return (slots[k] as { v: T }).v;
    },
    useCallback<T>(f: T, deps: readonly unknown[] | undefined) {
      return dispatcher.useMemo(() => f, deps);
    },
    useEffect(fn: () => unknown, deps: readonly unknown[] | undefined) {
      const k = at++;
      const s = slots[k] as Effect | undefined;
      if (!s) slots[k] = { deps: undefined, ran: false } satisfies Effect;
      if (!s || changed(s.deps, deps)) pending.push({ k, fn, deps });
    },
  };
  function render() {
    at = 0;
    pending = [];
    renders++;
    const before = internals.H;
    internals.H = dispatcher;
    try {
      tree = component(props);
    } finally {
      internals.H = before;
    }
    for (const p of pending) {
      const s = slots[p.k] as Effect;
      s.cleanup?.();
      s.deps = p.deps;
      const c = p.fn();
      s.cleanup = typeof c === "function" ? (c as () => void) : undefined;
      s.ran = true;
    }
  }
  render();
  return {
    /** the element tree of the last render */
    tree: () => tree,
    html: () => renderToStaticMarkup(tree),
    renders: () => renders,
    /** a new render with new props (the parent drew it again) */
    rerender(next: Partial<P>) {
      props = { ...props, ...next };
      render();
    },
    unmount() {
      alive = false;
      for (const s of slots) if (s && typeof s === "object" && "ran" in s) (s as Effect).cleanup?.();
    },
  };
}
