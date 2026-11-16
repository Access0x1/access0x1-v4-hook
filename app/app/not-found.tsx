import Link from "next/link";
import { Icon } from "../components/icons";

// A PAGE THAT IS NOT HERE, in the same look as the pages that are (a person who lands on a wrong address should still know where they are).
export default function NotFound() {
  return (
    <div className="empty">
      <span className="tile">
        <Icon name="help" size={26} />
      </span>
      <h1>This page is not here</h1>
      <p className="muted">The address may have changed. The pages of the kit start at the first one.</p>
      <Link className="btn" data-primary="true" href="/">
        Go to the first page
        <Icon name="arrow" size={18} />
      </Link>
    </div>
  );
}
