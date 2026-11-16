import type { Metadata } from "next";
import { SignPage } from "../../screens/sign";

export const metadata: Metadata = { title: "Sign" };

export default function Page() {
  return <SignPage />;
}
