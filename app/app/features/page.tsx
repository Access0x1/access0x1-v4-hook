import Link from "next/link";
import { Icon } from "../../components/icons";
import { FEATURE_GROUPS, featuresIn } from "../../lib/features";

export const metadata = { title: "Features" };

// FEATURES: every part of the kit, listed in chunks of at most five, each a card that opens the part alone. The Customer and Merchant pages are
// built from these, so this page is where a person sees the vocabulary the other pages speak.
export default function Features() {
  const groups = FEATURE_GROUPS.map((group) => ({ ...group, items: featuresIn(group.id) })).filter((group) => group.items.length > 0);
  return (
    <>
      <h1>Features</h1>
      <p className="lead">Every part of the kit, alone and in every state. The Customer and Merchant pages are built from these, so a person who has seen one page knows the next.</p>
      {groups.length === 0 ? (
        <div className="empty">
          <span className="tile">
            <Icon name="shield" size={26} />
          </span>
          <p>
            <strong>No feature is built yet.</strong>
          </p>
          <p className="muted">Each one appears here when it is built, with its own page.</p>
        </div>
      ) : (
        groups.map((group) => (
          <section key={group.id} aria-labelledby={`group-${group.id}`}>
            <h2 id={`group-${group.id}`}>{group.title}</h2>
            <ul className="cards">
              {group.items.map((feature) => (
                <li key={feature.slug}>
                  <Link className="card" href={`/features/${feature.slug}`}>
                    <span className="tile">
                      <Icon name={feature.icon} size={22} />
                    </span>
                    <strong>{feature.title}</strong>
                    <span className="muted">{feature.summary}</span>
                  </Link>
                </li>
              ))}
            </ul>
          </section>
        ))
      )}
    </>
  );
}
