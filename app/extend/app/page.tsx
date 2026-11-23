import type { Metadata } from "next";
import { Canonical, pageMetadata } from "../components/page-meta";
import { HomePage } from "../screens/home";

export const metadata: Metadata = pageMetadata("");

// THE FRONT PAGE: one sentence, the live pool, one thing to do (screens/home.tsx). The exit comes first, in the frame.
export default function Home() {
  return (
    <>
      <Canonical slug="" />
      <HomePage />
    </>
  );
}
