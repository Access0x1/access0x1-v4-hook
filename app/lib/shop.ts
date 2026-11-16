// A SHOP'S CART, AS PURE FUNCTIONS: adding and taking away, what is in it line by line, and what it comes to. The parts that show it (components/kit/shop-front.tsx)
// only draw what these decide.
//
//   - Money is whole cents, never a fraction of one: a total is the sum of whole numbers, so it is exact.
//   - A cart is a map from a product's id to how many (1 to 9: a number a person can hold in their head, and a limit that says so rather than failing).
//   - An id that is not a product (an old link, a changed catalogue) is ignored, never counted.

import { formatUsd } from "./money";
import type { Scene } from "./sample";

export type Product = { id: string; name: string; about: string; cents: number; scene: Scene; alt: string };
export type Cart = Readonly<Record<string, number>>;
export const MAX_QTY = 9;

/** One more of a product, up to the most a person can take at once. */
export function add(cart: Cart, id: string): Cart {
  const qty = cart[id] ?? 0;
  return qty >= MAX_QTY ? cart : { ...cart, [id]: qty + 1 };
}

/** One fewer of a product; the last one takes the product out of the cart altogether. */
export function remove(cart: Cart, id: string): Cart {
  const qty = cart[id] ?? 0;
  if (qty <= 0) return cart;
  if (qty === 1) {
    const { [id]: _gone, ...rest } = cart;
    return rest;
  }
  return { ...cart, [id]: qty - 1 };
}

export type Line = { product: Product; qty: number; cents: number };

/** The lines of a cart in the order of the catalogue, each with what it comes to. A product that is not in the catalogue, or with a quantity that is not 1 to 9, is left out. */
export function lines(cart: Cart, products: readonly Product[]): Line[] {
  return products.flatMap((product) => {
    const qty = cart[product.id] ?? 0;
    return Number.isInteger(qty) && qty >= 1 && qty <= MAX_QTY ? [{ product, qty, cents: product.cents * qty }] : [];
  });
}

export const totalCents = (list: readonly Line[]): number => list.reduce((sum, line) => sum + line.cents, 0);
export const itemCount = (list: readonly Line[]): number => list.reduce((sum, line) => sum + line.qty, 0);

/** Whole cents as dollars: 2500 is "$25.00". */
export const centsText = (cents: number): string => formatUsd(BigInt(cents), 2);

/** "3 items" / "1 item" / "Nothing yet". */
export const countWords = (count: number): string => (count === 0 ? "Nothing yet" : `${count} item${count === 1 ? "" : "s"}`);
