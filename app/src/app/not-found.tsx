import Link from "next/link";

export default function NotFound() {
  return (
    <>
      <h1>There is no screen at this address</h1>
      <p>
        The app has five screens. <Link href="/">Go to the pool</Link>.
      </p>
    </>
  );
}
