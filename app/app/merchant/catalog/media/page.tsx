import { MediaLibrary } from "../../../../components/kit/media";
import { PageHead } from "../../../../components/kit/page-head";
import { SampleTag } from "../../../../components/kit/sample-tag";

export const metadata = { title: "Media" };

// MEDIA: the pictures of the business. Drop them in, describe each one (a picture with no description cannot be published: the people who cannot see it
// are the ones the description is for), and publish. Nothing is sent anywhere by this page and nothing is saved: the first three pictures are the kit's
// sample, tagged, so the page is not empty before anyone has added one.
export default function Media() {
  return (
    <>
      <PageHead title="Media" lead="The pictures of your business. Describe each one before you publish it, for the people who cannot see it." actions={<SampleTag />} />
      <MediaLibrary />
    </>
  );
}
