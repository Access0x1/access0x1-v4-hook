// THE SHAPE OF AN ANSWER THAT IS NOT HERE YET (the Doherty threshold). The page paints at once with these, and the chain's answer takes
// their place when it arrives. They have the height of what replaces them, so nothing on the page moves when the answer comes.

export function StatusSkeleton() {
  return (
    <div className="status" aria-busy="true" aria-label="Checking this copy against the chain">
      <span className="skeleton" data-size="chip" />
      <span className="skeleton" data-size="chip" />
      <span className="skeleton" data-size="chip" />
    </div>
  );
}

/** The two sides of a payment before the router has quoted the price: the same two boxes and the one line under them, empty, so nothing moves when the numbers arrive. */
export function LegsSkeleton({ label }: { label: string }) {
  return (
    <div aria-busy="true" aria-label={label}>
      <div className="legs">
        <div className="leg">
          <span className="skeleton" data-size="label" />
          <span className="skeleton" data-size="amount" />
        </div>
        <span className="leg-join" aria-hidden="true" />
        <div className="leg">
          <span className="skeleton" data-size="label" />
          <span className="skeleton" data-size="amount" />
        </div>
      </div>
      <span className="skeleton" data-size="lines" />
      <span className="skeleton" data-size="row" />
    </div>
  );
}

export function PanelSkeleton({ label }: { label: string }) {
  return (
    <section className="panel" aria-busy="true" aria-label={label}>
      <span className="skeleton" data-size="title" />
      <span className="skeleton" />
      <span className="skeleton" />
      <span className="skeleton" data-size="block" />
    </section>
  );
}
