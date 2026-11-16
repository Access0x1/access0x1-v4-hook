"use client";

// THE MERCHANT'S ORDERS: the board, one column for each stage, with every order a button; and beside it the order that was chosen, with where it is (the
// four steps, a problem that stops the line) and the one thing to do next. Doing it moves the order to the next column at once, and the button answers in
// its four poses. Nothing is saved here (the orders are the kit's sample): the page says so when it answers, and an app passes its own orders and its own
// "next" call. The logic (which column, which step is next) is lib/delivery.ts.

import { useState } from "react";
import { STEP_ACTION, board, nextStep, type DeliveryEvent, type Order } from "../../lib/delivery";
import { ActionButton } from "../action-button";
import { useAction } from "../use-action";
import { DeliveryTimeline } from "./delivery";
import { SidePanel, Workspace } from "./side-panel";

export function OrdersWorkspace({ orders }: { orders: Order[] }) {
  const [list, setList] = useState<Order[]>(orders);
  const [chosen, setChosen] = useState<string | null>(null);
  const action = useAction();
  const columns = board(list);
  const order = list.find((o) => o.id === chosen) ?? null;
  const step = order && !order.problem ? nextStep(order.events) : null;

  function advance(id: string, to: DeliveryEvent["step"]) {
    setList((previous) => previous.map((o) => (o.id === id ? { ...o, events: [...o.events, { step: to, at: new Date().toISOString() }] } : o)));
  }
  function solve(id: string) {
    setList((previous) => previous.map((o) => (o.id === id ? { id: o.id, customer: o.customer, items: o.items, events: o.events } : o)));
  }

  return (
    <Workspace
      stack
      sideLabel="The order you chose"
      side={
        <SidePanel title={order ? `Order ${order.id}` : "Order"}>
          {order ? (
            <div className="detail">
              <dl className="facts">
                <dt>Customer</dt>
                <dd>{order.customer}</dd>
                <dt>Items</dt>
                <dd>{order.items}</dd>
              </dl>
              <DeliveryTimeline events={order.events} problem={order.problem ?? null} />
              {order.problem && (
                <>
                  <p className="notice bad" role="alert">
                    {order.problem.note}
                  </p>
                  <ActionButton
                    state={action.state}
                    idle="Mark the problem as solved"
                    busy="Saving…"
                    done="Solved"
                    onClick={() => void action.run(async () => { solve(order.id); return "This is a sample, so nothing was saved."; })}
                  />
                </>
              )}
              {step && (
                <ActionButton
                  primary
                  state={action.state}
                  idle={STEP_ACTION[step]}
                  busy="Saving…"
                  done="Done"
                  onClick={() => void action.run(async () => { advance(order.id, step); return "This is a sample, so nothing was saved."; })}
                />
              )}
              {!step && !order.problem && <p className="hint">This order has been delivered. There is nothing left to do.</p>}
              <p className="hint" data-kind={action.failed ? "error" : undefined} role="status">
                {action.message ?? ""}
              </p>
            </div>
          ) : (
            <p className="side-empty">Choose an order to see where it is and what to do next.</p>
          )}
        </SidePanel>
      }
    >
      <section className="panel" aria-labelledby="orders-board">
        <header className="panel-head">
          <h2 id="orders-board">By stage</h2>
        </header>
        <div className="board" role="group" aria-label="Orders by stage">
          {columns.map((column) => (
            <section key={column.id} className="board-col" aria-labelledby={`oc-${column.id}`}>
              <header>
                <strong id={`oc-${column.id}`}>{column.title}</strong>
                <span className="chip" data-state="neutral">
                  {column.orders.length}
                </span>
              </header>
              {column.orders.length === 0 ? (
                <p className="muted">Nothing here.</p>
              ) : (
                <ul>
                  {column.orders.slice(0, 5).map((o) => (
                    <li key={o.id}>
                      <button type="button" className="order order-pick" aria-pressed={chosen === o.id} onClick={() => setChosen(chosen === o.id ? null : o.id)}>
                        <strong>{o.id}</strong>
                        <span>{o.customer}</span>
                        <span className="muted">{o.items}</span>
                      </button>
                    </li>
                  ))}
                </ul>
              )}
              {column.orders.length > 5 && <p className="muted">+{column.orders.length - 5} more</p>}
            </section>
          ))}
        </div>
      </section>
    </Workspace>
  );
}
