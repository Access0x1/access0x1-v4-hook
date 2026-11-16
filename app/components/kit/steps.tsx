// WHERE YOU ARE IN A FEW STEPS: a numbered list with the step you are on marked (aria-current="step") and the ones before it done (a check), and, above it,
// the same said in words ("Step 2 of 4: Pick a time"), so the picture is never the only way to know. At most five steps (Miller). No hooks: it renders on
// the server, and the page decides which step is current.

import { LIMITS } from "../../lib/design";
import { stepStates, stepWords } from "../../lib/flow";
import { Icon } from "../icons";

export function Steps({ steps, current }: { steps: readonly string[]; current: number }) {
  const shown = steps.slice(0, LIMITS.group);
  const states = stepStates(shown.length, current);
  const at = states.indexOf("current");
  return (
    <div className="progress">
      <p className="progress-words" role="status">
        {stepWords(current, shown.length, shown[Math.max(0, at)] ?? "")}
      </p>
      <ol className="progress-steps" aria-label="Progress">
        {shown.map((step, i) => (
          <li key={step} data-state={states[i]} aria-current={states[i] === "current" ? "step" : undefined}>
            <span className="progress-mark" aria-hidden="true">
              {states[i] === "done" ? <Icon name="check" size={14} /> : i + 1}
            </span>
            <span>{step}</span>
          </li>
        ))}
      </ol>
    </div>
  );
}
