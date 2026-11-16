import { PanelSkeleton } from "../components/skeletons";

// Shown at once while a page works out its answer (the Doherty threshold: feedback inside 400 ms, in the shape of what is coming).
export default function Loading() {
  return <PanelSkeleton label="Loading the page" />;
}
