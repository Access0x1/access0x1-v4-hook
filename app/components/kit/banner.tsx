// A NOTICE IN THE PAGE: something the person should know, in the place it is about, in words, with a mark that matches its tone (never colour alone). A problem is
// announced at once (role alert); the others politely (role status), so a screen reader is not interrupted by news that can wait. It can be dismissed when the
// page gives it a way to. No hooks, so it renders on the server; dismissing is the page's own state.

import type { ReactNode } from "react";
import { Icon } from "../icons";

export type BannerTone = "info" | "ok" | "warn" | "bad";
const MARK = { info: "info", ok: "check", warn: "alert", bad: "alert" } as const;

export function Banner({ tone = "info", title, children, onDismiss }: { tone?: BannerTone; title?: string; children: ReactNode; onDismiss?: () => void }) {
  return (
    <div className="banner" data-tone={tone} role={tone === "bad" ? "alert" : "status"}>
      <span className="banner-mark" aria-hidden="true">
        <Icon name={MARK[tone]} size={18} />
      </span>
      <div className="banner-text">
        {title && <strong>{title}</strong>}
        <span>{children}</span>
      </div>
      {onDismiss && (
        <button type="button" className="ghost" onClick={onDismiss} aria-label="Dismiss this notice">
          <Icon name="close" size={16} />
        </button>
      )}
    </div>
  );
}
