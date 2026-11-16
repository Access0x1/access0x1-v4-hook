"use client";

// ONE ACTION AT A TIME, IN POSES. idle -> busy -> done | error -> idle (lib/ui-state.ts holds the whole logic; this file only keeps it in React).
//
//   - Busy starts in the same instant as the press, so the page answers inside the Doherty threshold even when the wallet takes seconds.
//   - A second press while busy is ignored. The pose is also kept in a ref so a double click in one frame sees "busy" before React has re-rendered:
//     one press can never become two transactions.
//   - `done` and `error` are held for a moment (HOLD_MS) and settle back to idle. The words of the result stay in `message` until the next run.

import { useCallback, useEffect, useRef, useState } from "react";
import { describeError } from "../lib/errors";
import { HOLD_MS, next, type UiEvent, type UiState } from "../lib/ui-state";

export type Action = {
  state: UiState;
  /** What the last run said: a note the job returned, or the reason it failed. It stays until the next run starts, so it can be read. */
  message: string | null;
  /** True when the last run failed. Like the message it stays until the next run: the pose settles back in a moment, the reason does not. */
  failed: boolean;
  run(job: () => Promise<string | void>): Promise<void>;
};

export function useAction(): Action {
  const [state, setState] = useState<UiState>("idle");
  const [message, setMessage] = useState<string | null>(null);
  const [failed, setFailed] = useState(false);
  const pose = useRef<UiState>("idle");
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  useEffect(() => () => clearTimeout(timer.current), []);

  const move = useCallback((event: UiEvent) => {
    pose.current = next(pose.current, event);
    setState(pose.current);
  }, []);

  const run = useCallback(
    async (job: () => Promise<string | void>) => {
      if (pose.current === "busy") return;
      clearTimeout(timer.current);
      setMessage(null);
      setFailed(false);
      move("start");
      try {
        const said = await job();
        if (typeof said === "string") setMessage(said);
        move("succeed");
        timer.current = setTimeout(() => move("reset"), HOLD_MS.done);
      } catch (e) {
        setMessage(describeError(e));
        setFailed(true);
        move("fail");
        timer.current = setTimeout(() => move("reset"), HOLD_MS.error);
      }
    },
    [move],
  );

  return { state, message, failed, run };
}
