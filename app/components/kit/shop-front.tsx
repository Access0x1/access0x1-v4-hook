"use client";

// A SHOP: the products with a quantity on each, and the cart beside them: what is in it line by line, what it comes to, and the one way forward (Pay). The logic
// (adding, taking away, the lines, the total in whole cents) is lib/shop.ts. The pictures are drawn from the look's own colours (the kit's sample). The cart lives
// in this tab only; "Pay" goes to the Pay page, which pays the merchant through the router: an app passes the cart to its own checkout.

import Link from "next/link";
import { useState } from "react";
import { MAX_QTY, add, centsText, countWords, itemCount, lines, remove, totalCents, type Cart, type Product } from "../../lib/shop";
import { Picture } from "./picture";
import { SampleArt } from "./sample-art";
import { Stepper } from "./stepper";

export function ShopFront({ products }: { products: readonly Product[] }) {
  const [cart, setCart] = useState<Cart>({});
  const list = lines(cart, products);
  const total = totalCents(list);
  const count = itemCount(list);
  return (
    <div className="shop">
      <ul className="products" aria-label="Products">
        {products.map((p) => (
          <li key={p.id} className="product">
            <Picture alt={p.alt} ratio="4/3">
              <SampleArt scene={p.scene} />
            </Picture>
            <div className="product-text">
              <strong>{p.name}</strong>
              <span className="muted">{p.about}</span>
              <span className="num product-price">{centsText(p.cents)}</span>
            </div>
            <Stepper name={p.name} qty={cart[p.id] ?? 0} max={MAX_QTY} onAdd={() => setCart((c) => add(c, p.id))} onRemove={() => setCart((c) => remove(c, p.id))} />
          </li>
        ))}
      </ul>
      <aside className="panel cart" aria-label="Your cart">
        <h2>Your cart</h2>
        <p className="muted" aria-live="polite">
          {countWords(count)}
        </p>
        {list.length > 0 && (
          <ul className="cart-lines">
            {list.map((line) => (
              <li key={line.product.id}>
                <span>
                  {line.qty} × {line.product.name}
                </span>
                <span className="num">{centsText(line.cents)}</span>
              </li>
            ))}
          </ul>
        )}
        <p className="cart-total">
          <span>Total</span>
          <strong className="num">{centsText(total)}</strong>
        </p>
        {count > 0 ? (
          <Link className="btn" data-primary="true" href="/">
            Pay {centsText(total)}
          </Link>
        ) : (
          <button type="button" data-primary="true" disabled>
            Pay
          </button>
        )}
        <p className="hint">The cart stays in this tab. Pay goes to the Pay page, which pays the merchant through the router.</p>
      </aside>
    </div>
  );
}
