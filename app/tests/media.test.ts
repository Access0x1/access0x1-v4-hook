// PICTURES AND VIDEO: the logic every path of the components draws from, and the sample content the demo pages show.

import { existsSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { LIMITS } from "../lib/design";
import { MOSAIC_MAX, NOTE, RATIOS, counter, isRatio, mosaic, pictureState, stepIndex, videoState } from "../lib/media";
import { SAMPLE_PICTURES, SAMPLE_VIDEO, SCENES } from "../lib/sample";

describe("what a picture frame shows", () => {
  it("nothing without a source, the placeholder while it loads, the picture when it has loaded, the failure when it could not", () => {
    expect(pictureState({ src: null, loaded: false, failed: false })).toBe("none");
    expect(pictureState({ src: "", loaded: true, failed: false })).toBe("none");
    expect(pictureState({ src: undefined, loaded: false, failed: false })).toBe("none");
    expect(pictureState({ src: "/a.jpg", loaded: false, failed: false })).toBe("loading");
    expect(pictureState({ src: "/a.jpg", loaded: true, failed: false })).toBe("ready");
    expect(pictureState({ src: "/a.jpg", loaded: false, failed: true })).toBe("failed");
  });

  it("a failure is never hidden by an earlier load (a picture that loaded and then broke says so)", () => {
    expect(pictureState({ src: "/a.jpg", loaded: true, failed: true })).toBe("failed");
  });

  it("the shapes are four, and only those are shapes", () => {
    expect([...RATIOS]).toEqual(["1/1", "4/3", "3/2", "16/9"]);
    for (const ratio of RATIOS) expect(isRatio(ratio)).toBe(true);
    expect(isRatio("2/1")).toBe(false);
    expect(isRatio(undefined)).toBe(false);
  });
});

describe("what a video frame shows", () => {
  it("nothing without a source, the player, or the failure", () => {
    expect(videoState({ src: null, failed: false })).toBe("none");
    expect(videoState({ src: "/a.mp4", failed: false })).toBe("ready");
    expect(videoState({ src: "/a.mp4", failed: true })).toBe("failed");
  });

  it("the words for an empty frame say what is missing", () => {
    expect(NOTE.pictureNone).toMatch(/No picture/);
    expect(NOTE.pictureFailed).toMatch(/could not be loaded/);
    expect(NOTE.videoNone).toMatch(/No video/);
    expect(NOTE.videoFailed).toMatch(/could not be played/);
  });
});

describe("a gallery is a group of at most five", () => {
  it("shows five at most (one large and four small) and counts the rest", () => {
    expect(MOSAIC_MAX).toBeLessThanOrEqual(LIMITS.group);
    const eight = [1, 2, 3, 4, 5, 6, 7, 8];
    expect(mosaic(eight)).toEqual({ shown: [1, 2, 3, 4, 5], hidden: 3 });
    expect(mosaic([1, 2])).toEqual({ shown: [1, 2], hidden: 0 });
    expect(mosaic([])).toEqual({ shown: [], hidden: 0 });
  });

  it("the viewer wraps around the ends, so it has no dead end, and an empty list stays put", () => {
    expect(stepIndex(0, -1, 8)).toBe(7);
    expect(stepIndex(7, 1, 8)).toBe(0);
    expect(stepIndex(3, 1, 8)).toBe(4);
    expect(stepIndex(3, -2, 8)).toBe(1);
    expect(stepIndex(0, 1, 1)).toBe(0);
    expect(stepIndex(5, 1, 0)).toBe(0);
    expect(stepIndex(0, -9, 8)).toBe(7);
  });

  it("counts from one, the way a person does", () => {
    expect(counter(0, 8)).toBe("1 of 8");
    expect(counter(7, 8)).toBe("8 of 8");
  });
});

describe("the sample content is honest about being a sample", () => {
  it("has a picture for every scene, each with words a person could use, no scene twice", () => {
    expect(SAMPLE_PICTURES.map((p) => p.id).sort()).toEqual([...SCENES].sort());
    for (const picture of SAMPLE_PICTURES) {
      expect(picture.alt.length, picture.id).toBeGreaterThanOrEqual(12);
      expect(picture.caption.length, picture.id).toBeGreaterThan(0);
    }
  });

  it("the sample video points at files that exist, and its captions are a real WebVTT file", () => {
    for (const path of [SAMPLE_VIDEO.src, SAMPLE_VIDEO.poster, SAMPLE_VIDEO.captions.src]) expect(existsSync(`public${path}`), path).toBe(true);
    expect(readFileSync(`public${SAMPLE_VIDEO.captions.src}`, "utf8").startsWith("WEBVTT")).toBe(true);
    expect(SAMPLE_VIDEO.type).toBe("video/mp4");
    expect(SAMPLE_VIDEO.captions.lang).toMatch(/^[a-z]{2}$/);
  });
});
