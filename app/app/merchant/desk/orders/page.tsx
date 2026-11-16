import { OrdersWorkspace } from "../../../../components/kit/orders";
import { PageHead } from "../../../../components/kit/page-head";
import { SampleTag } from "../../../../components/kit/sample-tag";
import { sampleOrders } from "../../../../lib/sample";

export const metadata = { title: "Orders" };
export const dynamic = "force-dynamic";

// ORDERS: every order by stage, with the one that is chosen beside the board and the one thing to do next. The orders are the kit's sample (tagged); an app
// gives the board its own orders and its own "next" call.
export default function Orders() {
  const orders = sampleOrders(new Date().toISOString());
  return (
    <>
      <PageHead title="Orders" lead="Every order by stage. Choose one to see where it is and what to do next." actions={<SampleTag />} />
      <OrdersWorkspace orders={orders} />
    </>
  );
}
