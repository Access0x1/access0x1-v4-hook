// SAMPLE DATA, SAID OUT LOUD. The kit's pages need something to show before an app has its own data, and "nothing invented is shown as real"
// is a rule of this repository: so every page that shows demo content carries this tag, in the warning colours, where the content starts.
// An app replaces the sample (lib/sample.ts) with its own data by props, and the tag goes with it. tests/kit-pages.test.ts fails a page
// that imports the sample and does not render the tag.

import { Icon } from "../icons";

export function SampleTag({ children = "Sample data" }: { children?: React.ReactNode }) {
  return (
    <span className="chip" data-state="unknown" role="note">
      <Icon name="alert" size={14} />
      {children}
    </span>
  );
}
