// WHO SOMEONE IS, drawn the way a name service draws a person: a round picture, the name in bold, the address small under it; and for a whole
// profile a banner, the picture lifted over its edge, the name, the address with Copy, a line about them and the records they chose to publish.
// The picture is drawn from the address (lib/identity.ts) when a person has not set one, so the same address looks the same everywhere and nothing
// is fetched. A name is a label someone chose: the address is always shown beside it, and records are shown as text, never followed.
// No hooks in these, so they render on the server; the Copy button is its own small client part.

import { avatarBackground, shortAddress, type Profile } from "../../lib/identity";
import { CopyButton } from "../copy-button";
import { Icon } from "../icons";

type Size = "sm" | "md" | "lg" | "xl";

/** A round picture made from the address. Decorative: the name next to it says who it is. */
export function Avatar({ address, size = "md" }: { address: string; size?: Size }) {
  return <span className="avatar" data-size={size} style={{ background: avatarBackground(address) }} aria-hidden="true" />;
}

/** The chip: the picture, the name (or the short address when there is none) and, under a name, the short address. */
export function Identity({ address, name, note, size = "md" }: { address: string; name?: string | null; note?: string; size?: Size }) {
  return (
    <span className="identity" data-size={size}>
      <Avatar address={address} size={size} />
      <span className="identity-text">
        <strong className="identity-name">{name || shortAddress(address)}</strong>
        {(name || note) && <span className="identity-sub">{note ?? shortAddress(address)}</span>}
      </span>
    </span>
  );
}

const RECORDS = [
  ["website", "Website", "link"],
  ["email", "Email", "mail"],
  ["x", "X", "user"],
  ["github", "GitHub", "user"],
] as const;

/** A whole profile card. The records are what the person published and are printed as given. */
export function ProfileCard({ profile }: { profile: Profile }) {
  const { address, name, about, records } = profile;
  const shown = RECORDS.filter(([key]) => records?.[key]);
  return (
    <article className="profile" aria-label={`Profile of ${name || shortAddress(address)}`}>
      <div className="profile-banner" style={{ background: avatarBackground(address) }} aria-hidden="true" />
      <div className="profile-main">
        <Avatar address={address} size="xl" />
        <div className="profile-id">
          <h3 className="profile-name">{name || shortAddress(address)}</h3>
          <p className="profile-address">
            <code title={address}>{shortAddress(address)}</code>
            <CopyButton text={address} />
          </p>
        </div>
      </div>
      {about && <p className="profile-about">{about}</p>}
      {shown.length > 0 && (
        <ul className="profile-records" aria-label="Records">
          {shown.map(([key, label, icon]) => (
            <li key={key} className="record">
              <Icon name={icon} size={16} />
              <span className="muted">{label}</span>
              <code>{records?.[key]}</code>
            </li>
          ))}
        </ul>
      )}
    </article>
  );
}
