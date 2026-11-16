import { SampleTag } from "../../components/kit/sample-tag";
import { ShopFront } from "../../components/kit/shop-front";
import { SAMPLE_PRODUCTS } from "../../lib/sample";

export const metadata = { title: "Shop" };

// SHOP: five things to buy, a quantity on each, and the cart beside them with what it comes to and the one way forward. The products are the kit's sample
// (tagged); an app passes its own catalogue and sends the cart to its own checkout.
export default function Shop() {
  return (
    <>
      <h1>Shop</h1>
      <p className="lead">Pick what you would like. The cart shows what it comes to before you pay.</p>
      <p>
        <SampleTag />
      </p>
      <ShopFront products={SAMPLE_PRODUCTS} />
    </>
  );
}
