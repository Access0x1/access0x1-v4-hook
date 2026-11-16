"use client";

// NOTICES THAT COME AND GO: a result the person did not wait on ("Saved", "That did not save"), shown in a corner, announced politely (a problem at once), gone after
// long enough to read twice (longer for a problem), and never more than three at once. Each has a Dismiss button, and the timer stops while the pointer or the
// keyboard is on it, so it cannot vanish under a person who is reading it. The logic (how many, how long, which goes first) is lib/flow.ts.

import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { dismissToast, pushToast, toastMs, type Toast } from "../../lib/flow";
import { Icon } from "../icons";

type Api = { show: (text: string, tone?: Toast["tone"]) => void };
const Context = createContext<Api | null>(null);

export function ToastProvider({ children }: { children: ReactNode }) {
  const [list, setList] = useState<Toast[]>([]);
  const next = useRef(0);
  const timers = useRef(new Map<number, ReturnType<typeof setTimeout>>());

  const drop = useCallback((id: number) => {
    clearTimeout(timers.current.get(id));
    timers.current.delete(id);
    setList((previous) => dismissToast(previous, id));
  }, []);
  const arm = useCallback((toast: Toast) => {
    clearTimeout(timers.current.get(toast.id));
    timers.current.set(toast.id, setTimeout(() => drop(toast.id), toastMs(toast)));
  }, [drop]);
  const show = useCallback((text: string, tone: Toast["tone"] = "ok") => {
    next.current += 1;
    const toast = { id: next.current, tone, text };
    setList((previous) => pushToast(previous, toast));
    arm(toast);
  }, [arm]);
  useEffect(() => {
    const live = timers.current;
    return () => live.forEach((t) => clearTimeout(t));
  }, []);
  const api = useMemo(() => ({ show }), [show]);

  return (
    <Context.Provider value={api}>
      {children}
      <div className="toasts" role="region" aria-label="Notifications">
        {list.map((toast) => (
          <div
            key={toast.id}
            className="toast"
            data-tone={toast.tone}
            role={toast.tone === "bad" ? "alert" : "status"}
            onPointerEnter={() => clearTimeout(timers.current.get(toast.id))}
            onPointerLeave={() => arm(toast)}
            onFocus={() => clearTimeout(timers.current.get(toast.id))}
            onBlur={() => arm(toast)}
          >
            <Icon name={toast.tone === "ok" ? "check" : toast.tone === "bad" ? "alert" : "info"} size={18} />
            <span>{toast.text}</span>
            <button type="button" className="ghost" onClick={() => drop(toast.id)} aria-label="Dismiss this notice">
              <Icon name="close" size={16} />
            </button>
          </div>
        ))}
      </div>
    </Context.Provider>
  );
}

export function useToast(): Api {
  const api = useContext(Context);
  if (!api) throw new Error("useToast needs a ToastProvider above it");
  return api;
}
