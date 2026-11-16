// THE DEMO OF EACH FEATURE, by slug: what /features/<slug> shows. A demo shows its feature in every state (empty, loading, full, wrong) with
// sample data from lib/sample.ts. tests/areas.test.ts holds this list and lib/features.ts together: a listed feature without a demo, or a
// demo without a listed feature, fails the build.

import type { ReactNode } from "react";
import { ChartDemo, IdentityDemo, PriceDemo, StatDemo, TableDemoPage } from "./demos/data";
import { BannerDemo, DialogDemo, MenuDemo, StepsDemo, TabsDemo, ToastDemo } from "./demos/flow";
import { AccentDemo } from "./demos/accent";
import { ChatDemo } from "./demos/chat";
import { NotificationsDemo } from "./demos/notifications";
import { JoinDemo } from "./demos/join";
import { PromoteDemo } from "./demos/promote";
import { ReferDemo } from "./demos/refer";
import { ShareDemo } from "./demos/share";
import { FieldsDemo } from "./demos/inputs";
import { SwapDemo, VenueDemo } from "./demos/markets";
import { GalleryDemo, PictureDemo, VideoDemo } from "./demos/media";
import { ReceiptDemo } from "./demos/money";
import { QrDemo } from "./demos/qr";
import { CalendarDemo, DeliveriesDemo } from "./demos/time";
import { HoursDemo, OrdersDemo, PlansDemo, ShopDemo, UploadDemo } from "./demos/work";

/** What a demo may be given: the page's query (a demo that asks the person something reads its answer here). A demo that does not need it ignores it. */
export type DemoProps = { query?: Record<string, string | string[] | undefined> };

/**
 * The demos that read something from the chain as well as show made-up examples. The page does not put its Sample data tag at the top of these: each says, in the place it
 * starts, which half is a reading and which is a sample, because one tag over both would call a reading a sample, or a sample a reading.
 */
export const MIXED: ReadonlySet<string> = new Set(["swap", "venue"]);

export const DEMOS: Record<string, (props: DemoProps) => ReactNode | Promise<ReactNode>> = {
  receipt: ReceiptDemo,
  picture: PictureDemo,
  gallery: GalleryDemo,
  video: VideoDemo,
  qr: QrDemo,
  calendar: CalendarDemo,
  deliveries: DeliveriesDemo,
  upload: UploadDemo,
  hours: HoursDemo,
  orders: OrdersDemo,
  stat: StatDemo,
  chart: ChartDemo,
  table: TableDemoPage,
  price: PriceDemo,
  swap: SwapDemo,
  venue: VenueDemo,
  identity: IdentityDemo,
  shop: ShopDemo,
  plans: PlansDemo,
  share: ShareDemo,
  promote: PromoteDemo,
  refer: ReferDemo,
  join: JoinDemo,
  chat: ChatDemo,
  notifications: NotificationsDemo,
  accent: AccentDemo,
  fields: FieldsDemo,
  tabs: TabsDemo,
  steps: StepsDemo,
  menu: MenuDemo,
  banner: BannerDemo,
  toast: ToastDemo,
  dialog: DialogDemo,
};
