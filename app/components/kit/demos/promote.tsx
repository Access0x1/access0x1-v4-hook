// THE DEMO OF THE POSTS A BUSINESS SHARES: the four ready-made posts, square or tall, drawn in the visitor's own browser; a business with nothing to post yet; and a business that writes right to left.
// The business is made up: its addresses end in .example, a name that can never be a real one, so nothing here goes anywhere.

import { SAMPLE_BUSINESS, SAMPLE_POST_PARTS } from "../../../lib/sample";
import { postsFor, type PostKind, type PostParts } from "../../../lib/share";
import { PostGallery, type GalleryPost } from "../promote";

const POST_TITLES: Record<PostKind, string> = { book: "The booking post", hours: "Today's hours", since: "How long it has been open", gifts: "Gift cards" };
const galleryOf = (parts: PostParts): GalleryPost[] => postsFor(parts).map((post) => ({ ...post, title: POST_TITLES[post.kind] }));
/** The address as it is printed on a post: no scheme. */
const shown = (link: string) => link.replace(/^https:\/\//, "");

/** A business that writes right to left: the same four rules, a different script. Made up like the rest (its address ends in .example). */
const ARABIC_PARTS: PostParts = {
  name: "حلاقة الحي",
  eyebrow: "احجز زيارتك",
  bookNow: "احجز الآن",
  hoursToday: null,
  story: null,
  giftCards: null,
  link: "https://halaqa.example/book",
  giftLink: null,
};

export function PromoteDemo() {
  return (
    <>
      <section className="panel" aria-labelledby="pr-posts">
        <h2 id="pr-posts">Posts a business can share today</h2>
        <p className="muted">
          Drawn here, in your browser, in the colours of the look you chose, with the business&apos;s address printed on them and a QR code a phone camera reads. The picture is never sent anywhere: it is the preview, the file you save and
          what the phone&apos;s share sheet takes. Change the words under it before you send.
        </p>
        <PostGallery id="promote-sample" posts={galleryOf(SAMPLE_POST_PARTS)} slug={SAMPLE_BUSINESS.slug} linkText={shown(SAMPLE_POST_PARTS.link)} name={SAMPLE_BUSINESS.name} />
      </section>

      <section className="panel" aria-labelledby="pr-empty">
        <h2 id="pr-empty">A business with nothing to post yet</h2>
        <p className="muted">A post is only offered when its words exist: no booking link, no post.</p>
        <PostGallery id="promote-empty" posts={[]} slug="newbusiness" linkText="" name="" />
      </section>

      <section className="panel" aria-labelledby="pr-rtl">
        <h2 id="pr-rtl">Another script, written right to left</h2>
        <p className="muted">The words are drawn with the device&apos;s own fonts, so a name in Arabic, Hindi, Thai or Chinese comes out right, and the address and the QR code swap sides.</p>
        <PostGallery id="promote-arabic" posts={galleryOf(ARABIC_PARTS)} slug="halaqa" linkText={shown(ARABIC_PARTS.link)} name={ARABIC_PARTS.name} rtl />
      </section>
    </>
  );
}
