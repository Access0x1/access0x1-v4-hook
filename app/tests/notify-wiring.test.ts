// THE BELL'S WIRING: what the part does when something is pressed, focused, opened or closed. The rules behind these are pure functions (lib/notify.ts, tested in tests/notify.test.ts);
// this file holds that the part CALLS them and does what they say: Escape puts the focus back on the bell, opening puts it on the first note, a Tab out of the list closes it, the focus
// is rescued only when it has fallen to the page behind, following a link reads the note (through onFollow when the app gave one and through onMarkRead when it did not) and closes the
// list unless a modifier key was held, Mark read and Mark all read tell the app, and the second half of a double click is stopped.
//
// There is no browser and no DOM library in this kit, so the part is run as the plain function it is: React's hooks are replaced by the smallest stand-ins (a ref is an object, state is a
// slot the test reads, an effect is a function the test calls), the tree the part returns is walked for the handlers it hands to its elements, and each handler is called with a
// stand-in for the event and for the elements it touches. What this cannot hold (a real focus ring, the platform's own popover, a real double click) is held by the browser run in the
// builder's report; what it holds is that no decision the part makes can be lost without a test going red.

import { describe, expect, it, vi } from "vitest";

// The hooks the part uses, replaced for this file only (a ref, a state, a memo and an effect are the whole of them). The slot of each is by the order it is called in, as React's own is.
const hooks = vi.hoisted(() => ({ slots: [] as { current?: unknown; value?: unknown }[], at: 0, effects: [] as (() => void)[] }));
vi.mock("react", async (original) => {
  const real = await original<typeof import("react")>();
  return {
    ...real,
    useId: () => "bell",
    useRef: (initial: unknown) => {
      const slot = (hooks.slots[hooks.at] ??= { current: initial });
      hooks.at += 1;
      return slot;
    },
    useState: (initial: unknown) => {
      const slot = (hooks.slots[hooks.at] ??= { value: initial });
      hooks.at += 1;
      return [slot.value, (next: unknown) => (slot.value = typeof next === "function" ? (next as (v: unknown) => unknown)(slot.value) : next)];
    },
    useMemo: (make: () => unknown) => make(),
    useEffect: (run: () => void) => {
      hooks.effects.push(run);
    },
  };
});

import { NotificationBell } from "../components/kit/notifications";
import type { Note } from "../lib/notify";

// The slots, in the order the part asks for them: the bell's ref, the list's ref, what had the focus last, the last press, then open and the clock.
const TRIGGER = 0;
const PANEL = 1;
const MEMORY = 2;
const PRESS = 3;
const OPEN = 4;
const CLOCK = 5;
// The effects, in the order the part declares them: the clock, the list staying under the bell, the focus rescue.
const RESCUE = 2;

class Thing {}
class El extends Thing {
  dataset: Record<string, string>;
  focus = vi.fn(() => {
    doc.activeElement = this;
  });
  constructor(key?: string, public nav?: string) {
    super();
    this.dataset = key === undefined ? {} : { key };
  }
}
class Panel extends El {
  controls: El[] = [];
  style: Record<string, string> = {};
  offsetWidth = 360;
  offsetHeight = 300;
  hidePopover = vi.fn();
  list = { scrollTop: 0 };
  querySelectorAll() {
    return this.controls;
  }
  querySelector(selector: string) {
    if (selector === ".notify-list") return this.list;
    return selector === '[data-nav="note"]' ? (this.controls.find((one) => one.nav === "note") ?? null) : null;
  }
  contains(other: unknown) {
    return other === this || this.controls.includes(other as El);
  }
}
class Bell extends El {
  getBoundingClientRect() {
    return { top: 20, right: 1200, bottom: 60, left: 1160 };
  }
}
const body = new El();
const doc: { activeElement: unknown; body: El; documentElement: { clientWidth: number } } = { activeElement: body, body, documentElement: { clientWidth: 1280 } };
vi.stubGlobal("Node", Thing);
vi.stubGlobal("HTMLElement", El);
vi.stubGlobal("document", doc);
const win = { innerHeight: 800, addEventListener() {}, removeEventListener() {} };
vi.stubGlobal("window", win);

// ---- walking what the part returns ---------------------------------------------------------------------------------------------------------

type Node_ = { type: unknown; props: Record<string, unknown> };
const isElement = (node: unknown): node is Node_ => typeof node === "object" && node !== null && "props" in node;
function every(node: unknown, found: Node_[] = []): Node_[] {
  if (Array.isArray(node)) for (const child of node) every(child, found);
  else if (isElement(node)) {
    found.push(node);
    // a note is its own function component (no hooks in it): it is run so that its buttons and its link are in the walk
    if (typeof node.type === "function" && node.type.name === "NoteItem") every((node.type as (props: unknown) => unknown)(node.props), found);
    every(node.props.children, found);
  }
  return found;
}
type Handler = (event: unknown) => void;
const handler = (one: Node_ | undefined, name: string): Handler => {
  const fn = one?.props[name];
  if (typeof fn !== "function") throw new Error(`no ${name} on ${String(one?.props["data-key"] ?? one?.type)}`);
  return fn as Handler;
};

const NOW = "2026-11-15T12:00:00.000Z";
const note = (id: string, over: Partial<Note> = {}): Note => ({ id, title: `Note ${id}`, at: "2026-11-15T11:00:00.000Z", read: false, href: `/merchant/desk/${id}`, ...over });
const SIX: Note[] = [note("a"), note("b"), note("c", { read: true }), note("d", { href: undefined })];

type Bed = ReturnType<typeof bed>;
/** The part, drawn once with a bell, a list and some things to press in it. `open` says whether the list is open when it is drawn. */
function bed(over: { notes?: Note[]; onFollow?: (id: string) => void; seeAllHref?: string; open?: boolean; now?: string | null } = {}) {
  const onMarkRead = vi.fn();
  const onMarkAllRead = vi.fn();
  const trigger = new Bell();
  const panel = new Panel();
  panel.controls = [new El("bar:all", "bar"), new El("bar:close", "bar"), new El("a:link", "note"), new El("a:read", "note"), new El("b:link", "note"), new El("b:read", "note")];
  hooks.slots = [];
  const props = { notes: over.notes ?? SIX, now: over.now === null ? undefined : (over.now ?? NOW), onMarkRead, onMarkAllRead, onFollow: over.onFollow, seeAllHref: over.seeAllHref };
  const draw = () => {
    hooks.at = 0;
    hooks.effects = [];
    return NotificationBell(props);
  };
  draw();
  (hooks.slots[TRIGGER] as { current: unknown }).current = trigger;
  (hooks.slots[PANEL] as { current: unknown }).current = panel;
  (hooks.slots[OPEN] as { value: unknown }).value = over.open ?? false;
  doc.activeElement = body;
  const tree = draw();
  const all = every(tree);
  const find = (key: string): Node_ => {
    const one = all.find((el) => el.props["data-key"] === key);
    if (!one) throw new Error(`nothing with the key ${key}`);
    return one;
  };
  const list = all.find((el) => el.props.popover === "auto");
  return {
    trigger,
    panel,
    onMarkRead,
    onMarkAllRead,
    find,
    all,
    draw,
    list: (name: string): Handler => handler(list, name),
    memory: () => (hooks.slots[MEMORY] as { current: unknown }).current,
    press: () => (hooks.slots[PRESS] as { current: unknown }).current,
    open: () => (hooks.slots[OPEN] as { value: unknown }).value,
    rescue: () => (hooks.effects[RESCUE] as () => void)(),
    clockEffect: () => (hooks.effects[0] as () => void)(),
    clock: () => (hooks.slots[CLOCK] as { value: unknown }).value,
  };
}
const plain = { metaKey: false, ctrlKey: false, shiftKey: false, altKey: false, preventDefault: vi.fn() };
/** A click on one of the part's things to press, with the element it landed on. */
const clickOn = (b: Bed, key: string, extra: Record<string, unknown> = {}) => handler(b.find(key), "onClick")({ ...plain, currentTarget: b.panel.controls.find((c) => c.dataset.key === key), ...extra });

describe("Escape, the arrow keys and the first note", () => {
  it("puts the focus back on the bell on Escape (the platform closes the list itself), and does not move it with the arrow keys' help", () => {
    const b = bed({ open: true });
    const stop = vi.fn();
    b.list("onKeyDown")({ key: "Escape", preventDefault: stop });
    expect(b.trigger.focus).toHaveBeenCalledTimes(1);
    expect(stop).not.toHaveBeenCalled();
    expect(b.panel.controls.every((c) => c.focus.mock.calls.length === 0)).toBe(true);
  });

  it("moves between the things to press with the arrow keys, Home and End, and keeps the keys it does not use", () => {
    const b = bed({ open: true });
    const [first, second, , , , last] = b.panel.controls as [El, El, El, El, El, El];
    doc.activeElement = first;
    const stop = vi.fn();
    b.list("onKeyDown")({ key: "ArrowDown", preventDefault: stop });
    expect(second.focus).toHaveBeenCalledTimes(1);
    expect(stop).toHaveBeenCalledTimes(1);
    doc.activeElement = first;
    b.list("onKeyDown")({ key: "ArrowUp", preventDefault: stop });
    expect(last.focus).toHaveBeenCalledTimes(1); // round the end
    const other = vi.fn();
    doc.activeElement = first;
    b.list("onKeyDown")({ key: "a", preventDefault: other });
    expect(other).not.toHaveBeenCalled();
    expect(b.trigger.focus).not.toHaveBeenCalled();
  });

  it("opening puts the focus on the first note's link, or on the list itself when there is no note to press, and hides the list until it is placed", () => {
    const b = bed();
    b.list("onBeforeToggle")({ newState: "open" });
    expect(b.panel.style.visibility).toBe("hidden");
    b.list("onToggle")({ newState: "open" });
    expect(b.open()).toBe(true);
    const link = b.panel.controls[2] as El;
    expect(link.focus).toHaveBeenCalledTimes(1);
    expect(b.panel.focus).not.toHaveBeenCalled();
    expect(b.panel.style.visibility).toBe(""); // placed: shown
    expect(b.panel.style.left).toBe("840px"); // the bell's right edge (1200) less the list's width (360)
    expect(b.panel.style.top).toBe("66px"); // 6 px under the bell

    const empty = bed({ notes: [] });
    empty.panel.controls = [new El("bar:close", "bar")];
    empty.list("onToggle")({ newState: "open" });
    expect(empty.panel.focus).toHaveBeenCalledTimes(1);
    expect((empty.panel.controls[0] as El).focus).not.toHaveBeenCalled();
  });

  it("makes the list as tall as the room it has when it does not fit under the bell or over it (the notes scroll inside it), and leaves its height alone when it fits", () => {
    const fits = bed();
    fits.list("onToggle")({ newState: "open" });
    expect(fits.panel.style.maxHeight).toBe(""); // it fits: no limit set
    win.innerHeight = 200;
    try {
      const tight = bed();
      tight.list("onToggle")({ newState: "open" });
      expect(tight.panel.style.maxHeight).toBe("126px"); // 200 less the bell's bottom (60), the gap (6) and the margin (8)
      expect(tight.panel.style.top).toBe("66px");
    } finally {
      win.innerHeight = 800;
    }
  });

  it("reads the clock when the list opens, and when the page is in the browser, only when the app gave no time of its own (the words about how long ago are then the same on the server and in a test)", () => {
    const own = bed();
    own.clockEffect();
    own.list("onToggle")({ newState: "open" });
    expect(own.clock()).toBeNull();
    const reads = bed({ now: null });
    expect(reads.clock()).toBeNull(); // not before the page is in the browser
    reads.clockEffect();
    expect(reads.clock()).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/);
    const opens = bed({ now: null });
    opens.list("onToggle")({ newState: "open" });
    expect(opens.clock()).toMatch(/^\d{4}-\d{2}-\d{2}T/);
  });

  it("closing leaves the focus where it is and forgets what had it", () => {
    const b = bed({ open: true });
    b.list("onFocus")({ target: b.panel.controls[3] });
    expect(b.memory()).toEqual({ key: "a:read", index: 3 });
    b.list("onToggle")({ newState: "closed" });
    expect(b.open()).toBe(false);
    expect(b.memory()).toBeNull();
    expect(b.panel.controls.every((c) => c.focus.mock.calls.length === 0)).toBe(true);
    expect(b.panel.focus).not.toHaveBeenCalled();
  });
});

describe("the focus leaving the list", () => {
  it("closes the list when the focus goes to somewhere else on the page (a Tab past the last button), as a menu does", () => {
    const b = bed({ open: true });
    b.list("onBlur")({ relatedTarget: new El("page"), currentTarget: b.panel });
    expect(b.panel.hidePopover).toHaveBeenCalledTimes(1);
  });

  it("does not close it when the focus goes to a thing inside it, to the bell (the bell answers its own press), to nothing, or to what is not an element", () => {
    const b = bed({ open: true });
    for (const to of [b.panel.controls[2], b.trigger, null, undefined, { not: "a node" }]) b.list("onBlur")({ relatedTarget: to, currentTarget: b.panel });
    expect(b.panel.hidePopover).not.toHaveBeenCalled();
  });
});

describe("the focus after a change, when what had it is gone", () => {
  /** The list remembers a thing that had the focus, then the thing goes (the list changes), and the page behind has the focus. */
  function gone(b: Bed, key: string) {
    const had = b.panel.controls.find((c) => c.dataset.key === key) as El;
    doc.activeElement = had;
    b.list("onFocus")({ target: had });
    b.panel.controls = b.panel.controls.filter((c) => c !== had);
  }

  it("hands the focus to the thing that took its place when it has fallen to the page behind the list (the body)", () => {
    const b = bed({ open: true });
    gone(b, "a:read");
    doc.activeElement = body;
    b.rescue();
    expect(b.panel.controls[3]?.focus).toHaveBeenCalledTimes(1); // the thing now in its place: b:link
    expect(b.panel.controls.filter((c) => c.focus.mock.calls.length > 0)).toHaveLength(1);
  });

  it("hands it to the same thing when that is still there, and to the last when the last was the one that went", () => {
    const b = bed({ open: true });
    const last = b.panel.controls[5] as El;
    doc.activeElement = last;
    b.list("onFocus")({ target: last });
    b.panel.controls = [...b.panel.controls.slice(0, 5)];
    doc.activeElement = body;
    b.rescue();
    expect((b.panel.controls[4] as El).focus).toHaveBeenCalledTimes(1);
  });

  it("when nothing is left to press the list itself has the focus", () => {
    const b = bed({ open: true });
    gone(b, "bar:close");
    b.panel.controls = [];
    doc.activeElement = body;
    b.rescue();
    expect(b.panel.focus).toHaveBeenCalledTimes(1);
  });

  it("does not take the focus from something else that has it (a field on the page, the bell): only from the page behind, and also when nothing has it", () => {
    const b = bed({ open: true });
    gone(b, "a:read");
    const field = new El("field");
    doc.activeElement = field;
    b.rescue();
    expect(b.panel.controls.every((c) => c.focus.mock.calls.length === 0)).toBe(true);
    expect(b.panel.focus).not.toHaveBeenCalled();
    doc.activeElement = null;
    b.rescue();
    expect(b.panel.controls[3]?.focus).toHaveBeenCalledTimes(1);
  });

  it("does nothing when the list is closed, or when nothing in it had the focus", () => {
    const closed = bed({ open: false });
    gone(closed, "a:read");
    doc.activeElement = body;
    closed.rescue();
    expect(closed.panel.controls.every((c) => c.focus.mock.calls.length === 0)).toBe(true);
    const unfocused = bed({ open: true });
    doc.activeElement = body;
    unfocused.rescue();
    expect(unfocused.panel.controls.every((c) => c.focus.mock.calls.length === 0)).toBe(true);
    expect(unfocused.panel.focus).not.toHaveBeenCalled();
  });
});

describe("following a link", () => {
  it("reads the note through onMarkRead when the app gave no onFollow, and closes the list", () => {
    const b = bed();
    clickOn(b, "a:link");
    expect(b.onMarkRead).toHaveBeenCalledTimes(1);
    expect(b.onMarkRead).toHaveBeenCalledWith("a");
    expect(b.panel.hidePopover).toHaveBeenCalledTimes(1);
  });

  it("tells onFollow and not onMarkRead when the app gave one", () => {
    const onFollow = vi.fn();
    const b = bed({ onFollow });
    clickOn(b, "a:link");
    expect(onFollow).toHaveBeenCalledTimes(1);
    expect(onFollow).toHaveBeenCalledWith("a");
    expect(b.onMarkRead).not.toHaveBeenCalled();
    expect(b.panel.hidePopover).toHaveBeenCalledTimes(1);
  });

  it("keeps the list open and still reads the note when the link is opened somewhere else with a modifier key", () => {
    for (const key of ["metaKey", "ctrlKey", "shiftKey", "altKey"]) {
      const b = bed();
      clickOn(b, "a:link", { [key]: true });
      expect(b.onMarkRead, key).toHaveBeenCalledWith("a");
      expect(b.panel.hidePopover, key).not.toHaveBeenCalled();
    }
  });

  it("tells no one about a note that was read already (it only closes the list), and the See all link tells no one either", () => {
    const onFollow = vi.fn();
    const b = bed({ notes: [note("a", { read: true })], onFollow, seeAllHref: "/merchant/money/sales" });
    clickOn(b, "a:link");
    expect(onFollow).not.toHaveBeenCalled();
    expect(b.onMarkRead).not.toHaveBeenCalled();
    expect(b.panel.hidePopover).toHaveBeenCalledTimes(1);
    handler(b.find("bar:all-notes"), "onClick")({ ...plain });
    expect(onFollow).not.toHaveBeenCalled();
    expect(b.onMarkRead).not.toHaveBeenCalled();
    expect(b.panel.hidePopover).toHaveBeenCalledTimes(2);
  });

  it("reads a note whose read is not a boolean when its link is followed, because it is new", () => {
    const b = bed({ notes: [note("a", { read: "false" as never })] });
    clickOn(b, "a:link");
    expect(b.onMarkRead).toHaveBeenCalledWith("a");
  });
});

describe("the buttons", () => {
  it("Mark read tells the app which note, and remembers the button so the focus can follow it", () => {
    const b = bed();
    clickOn(b, "a:read");
    expect(b.onMarkRead).toHaveBeenCalledTimes(1);
    expect(b.onMarkRead).toHaveBeenCalledWith("a");
    expect(b.memory()).toEqual({ key: "a:read", index: 3 });
  });

  it("Mark all read tells the app, and remembers the button", () => {
    const b = bed();
    clickOn(b, "bar:all");
    expect(b.onMarkAllRead).toHaveBeenCalledTimes(1);
    expect(b.onMarkRead).not.toHaveBeenCalled();
    expect(b.memory()).toEqual({ key: "bar:all", index: 0 });
  });

  it("Close closes the list and puts the focus on the bell", () => {
    const b = bed({ open: true });
    clickOn(b, "bar:close");
    expect(b.panel.hidePopover).toHaveBeenCalledTimes(1);
    expect(b.trigger.focus).toHaveBeenCalledTimes(1);
  });

  it("remembers nothing for a thing that is not pressed in the list (the list itself, a heading)", () => {
    const b = bed({ open: true });
    b.list("onFocus")({ target: new El() });
    expect(b.memory()).toBeNull();
    b.list("onFocus")({ target: new El("stray") }); // a key, but not one of the things to press
    expect(b.memory()).toBeNull();
  });
});

describe("the second half of a double click", () => {
  const press = (at: number, x: number, y: number, detail: number) => ({ timeStamp: at, clientX: x, clientY: y, detail, preventDefault: vi.fn(), stopPropagation: vi.fn() });

  it("is stopped before anything in the list sees it: prevented and not passed on, and the first press is let through", () => {
    const b = bed({ open: true });
    const first = press(1000, 100, 100, 1);
    b.list("onClickCapture")(first);
    expect(first.preventDefault).not.toHaveBeenCalled();
    expect(first.stopPropagation).not.toHaveBeenCalled();
    const second = press(1150, 102, 101, 2);
    b.list("onClickCapture")(second);
    expect(second.preventDefault).toHaveBeenCalledTimes(1);
    expect(second.stopPropagation).toHaveBeenCalledTimes(1);
  });

  it("lets a press through that is late or far from the one before, and remembers the one it let through", () => {
    const b = bed({ open: true });
    b.list("onClickCapture")(press(1000, 100, 100, 1));
    const late = press(1600, 100, 100, 1);
    b.list("onClickCapture")(late);
    expect(late.stopPropagation).not.toHaveBeenCalled();
    const far = press(1700, 400, 400, 1);
    b.list("onClickCapture")(far);
    expect(far.stopPropagation).not.toHaveBeenCalled();
    expect(b.press()).toEqual({ at: 1700, x: 400, y: 400, detail: 1 });
  });

  it("forgets the last press when the list opens or closes, so the first press in a list is never held back by the last list's", () => {
    const b = bed({ open: true });
    b.list("onClickCapture")(press(1000, 100, 100, 1));
    expect(b.press()).not.toBeNull();
    b.list("onToggle")({ newState: "open" });
    expect(b.press()).toBeNull();
    const again = press(1100, 100, 100, 1);
    b.list("onClickCapture")(again);
    expect(again.stopPropagation).not.toHaveBeenCalled();
  });
});

describe("the harness can fail", () => {
  it("finds the handlers it is asked for and says when one is not there (a control for every test above)", () => {
    const b = bed();
    expect(() => b.find("nothing:here")).toThrow(/nothing with the key/);
    expect(() => handler(b.find("a:link"), "onNothing")).toThrow(/no onNothing/);
    expect(b.all.length).toBeGreaterThan(10);
    expect(b.find("d:read")).toBeTruthy();
    expect(() => b.find("d:link")).toThrow(); // a note with no address has no link to press
  });
});
