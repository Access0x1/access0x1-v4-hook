// POSE TO POSE: an action is a small set of key poses, and the stylesheet draws the in-betweens.
//
// idle -> busy -> done | error -> idle. Each pose is a `data-state` the CSS knows (app/globals.css), so the motion between two poses is one
// transition or one keyframe, never a script that moves things frame by frame. This file is the whole of the logic: which pose may follow
// which, and how long the short ones are held. It has no timers and no React, so a test can walk every path.
//
//   - A press while busy is ignored: one thing at a time, so a second tap can never send a second transaction.
//   - `done` and `error` are held briefly and then settle back to idle (the follow-through): HOLD_MS.
//   - Busy starts in the same moment as the press. The Doherty threshold says a person needs an answer within 400 ms; the poses answer at once.

export type UiState = "idle" | "busy" | "done" | "error";
export type UiEvent = "start" | "succeed" | "fail" | "reset";

export const POSES: readonly UiState[] = ["idle", "busy", "done", "error"];

export const TRANSITIONS: Record<UiState, Partial<Record<UiEvent, UiState>>> = {
  idle: { start: "busy" },
  busy: { succeed: "done", fail: "error" },
  done: { start: "busy", reset: "idle" },
  error: { start: "busy", reset: "idle" },
};

/** The pose after an event; an event the pose has no answer to changes nothing. */
export const next = (state: UiState, event: UiEvent): UiState => TRANSITIONS[state][event] ?? state;

/** How long a finished pose is held before it settles back to idle, in milliseconds: the celebration is short, the shake shorter. */
export const HOLD_MS = { done: 1600, error: 700 } as const;
