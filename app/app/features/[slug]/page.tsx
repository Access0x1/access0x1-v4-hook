import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { DEMOS, MIXED } from "../../../components/kit/demos";
import { SampleTag } from "../../../components/kit/sample-tag";
import { FEATURES, featureBySlug } from "../../../lib/features";

type Props = { params: Promise<{ slug: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> };

export function generateStaticParams() {
  return FEATURES.map((feature) => ({ slug: feature.slug }));
}

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { slug } = await params;
  const feature = featureBySlug(slug);
  return { title: feature ? feature.title : "Feature" };
}

// ONE FEATURE, ALONE: its name, what it is for, the tag that says the content is a sample, and the demo in every state.
export default async function Feature({ params, searchParams }: Props) {
  const { slug } = await params;
  const query = await searchParams;
  const feature = featureBySlug(slug);
  const Demo = DEMOS[slug];
  if (!feature || !Demo) notFound();
  return (
    <>
      <h1>{feature.title}</h1>
      <p className="lead">{feature.summary}</p>
      {!MIXED.has(slug) && (
        <p>
          <SampleTag />
        </p>
      )}
      <Demo query={query} />
    </>
  );
}
