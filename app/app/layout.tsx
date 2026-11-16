import type { Metadata } from "next";
import { cookies } from "next/headers";
import Link from "next/link";
import { Suspense } from "react";
import { AreaNav } from "../components/area-nav";
import { ConnectButton } from "../components/connect-button";
import { SiteNav } from "../components/site-nav";
import { StatusSkeleton } from "../components/skeletons";
import { StatusLine } from "../components/status-line";
import { ThemeSwitch } from "../components/theme-switch";
import { WalletProvider } from "../components/wallet-context";
import { BRAND } from "../lib/brand";
import { DEFAULT_THEME, SCHEME_COOKIE, THEME_COOKIE, isScheme, isTheme } from "../lib/design";
import "./globals.css";

export const metadata: Metadata = {
  title: { default: BRAND.name, template: `%s · ${BRAND.name}` },
  description: BRAND.description,
};

// The status line reads the chain and the files of this copy on every request, and the look comes from the visitor's cookie: never bake either into the build.
export const dynamic = "force-dynamic";

// THE FRAME OF EVERY PAGE, in the order people expect it (Jakob): the way past the header, a sticky bar with the name, the pages (the one you
// are on marked) and the wallet at the right, then the status. The status is STREAMED: the page paints at once with its skeleton and the
// answer replaces it when the chain has replied (the Doherty threshold: a slow chain never makes the page slow).
//
// The look is a theme name on <html>: the visitor's cookie, else KIT_THEME, else the default (lib/design.ts, app/globals.css). The
// server writes it into the first byte, so there is never a flash of the wrong look.
export default async function RootLayout({ children }: { children: React.ReactNode }) {
  const jar = await cookies();
  const chosen = jar.get(THEME_COOKIE)?.value;
  const theme = isTheme(chosen) ? chosen : isTheme(process.env.KIT_THEME) ? process.env.KIT_THEME : DEFAULT_THEME;
  const saved = jar.get(SCHEME_COOKIE)?.value;
  const scheme = isScheme(saved) ? saved : "auto";
  return (
    <html lang="en" data-theme={theme} data-scheme={scheme === "auto" ? undefined : scheme}>
      <body>
        <a className="skip" href="#main">
          Skip to content
        </a>
        <WalletProvider>
          <header className="site-bar">
            <div className="site-bar-inner">
              <Link className="brand" href="/">
                <span className="brand-mark" aria-hidden="true" />
                {BRAND.name}
              </Link>
              <SiteNav />
              <ConnectButton />
            </div>
          </header>
          <AreaNav />
          <div className="status-row">
            <Suspense fallback={<StatusSkeleton />}>
              <StatusLine />
            </Suspense>
          </div>
          <main id="main" tabIndex={-1}>
            {children}
          </main>
        </WalletProvider>
        <footer>
          <ThemeSwitch theme={theme} scheme={scheme} />
          <p>
            A GitHat template, MIT licensed. Draft: not released. <Link href="/verify">Check this copy</Link> · <a href="/claim">Claim without this app</a> · Report a problem: see SECURITY.md.
          </p>
        </footer>
      </body>
    </html>
  );
}
