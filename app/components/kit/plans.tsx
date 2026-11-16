"use client";

// PLANS: at most three cards (Hick), each with its name, what it costs and how often, what it includes, and one button; a switch between paying by the month
// and by the year, where the year says exactly what it saves (two months, because a year costs ten) and what that comes to by the month. The recommended plan
// is marked in words as well as by its edge, and has the page's one primary button. The sums are lib/flow.ts; the money is whole cents (lib/shop.ts).

import Link from "next/link";
import { useState } from "react";
import { FREE_MONTHS, planPrice, type Billing, type Plan } from "../../lib/flow";
import { LIMITS } from "../../lib/design";
import { centsText } from "../../lib/shop";
import { Icon } from "../icons";

export function Plans({ plans, choose = "/" }: { plans: readonly Plan[]; choose?: string }) {
  const [billing, setBilling] = useState<Billing>("monthly");
  return (
    <div className="plans-wrap">
      <div className="seg" role="group" aria-label="How you pay">
        <button type="button" aria-pressed={billing === "monthly"} onClick={() => setBilling("monthly")}>
          Monthly
        </button>
        <button type="button" aria-pressed={billing === "yearly"} onClick={() => setBilling("yearly")}>
          Yearly, {FREE_MONTHS} months free
        </button>
      </div>
      <ul className="plans">
        {plans.slice(0, LIMITS.choices).map((plan) => {
          const price = planPrice(plan, billing);
          return (
            <li key={plan.id} className="plan" data-recommended={plan.recommended ? "true" : undefined}>
              {plan.recommended && <span className="chip" data-state="neutral">Recommended</span>}
              <h3>{plan.name}</h3>
              <p className="plan-price">
                <strong className="num">{centsText(price.chargeCents)}</strong>
                <span className="muted"> a {price.every}</span>
              </p>
              <p className="hint">{billing === "yearly" ? `${centsText(price.perMonthCents)} a month, because a year costs ${12 - FREE_MONTHS} months` : "Cancel whenever you like"}</p>
              <ul className="plan-points">
                {plan.points.map((point) => (
                  <li key={point}>
                    <Icon name="check" size={16} />
                    {point}
                  </li>
                ))}
              </ul>
              <Link className="btn" data-primary={plan.recommended ? "true" : "false"} href={choose}>
                Choose {plan.name}
              </Link>
            </li>
          );
        })}
      </ul>
    </div>
  );
}
