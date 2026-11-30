import { test } from "node:test";
import assert from "node:assert/strict";
import { PNG } from "pngjs";
import { fitSize, downscaleRgba, encodePng } from "../src/image.js";

test("fitSize keeps small screens as they are", () => {
  assert.deepEqual(fitSize(1024, 768, 1280), { width: 1024, height: 768 });
});

test("fitSize shrinks the longest edge to the limit", () => {
  assert.deepEqual(fitSize(1920, 1080, 1280), { width: 1280, height: 720 });
  assert.deepEqual(fitSize(1080, 1920, 1280), { width: 720, height: 1280 });
});

test("downscaleRgba averages pixels and makes them opaque", () => {
  // 2x1 image: one black pixel and one white pixel, alpha 0 as VNC sends it.
  const source = Buffer.from([0, 0, 0, 0, 255, 255, 255, 0]);
  const result = downscaleRgba(source, 2, 1, 1, 1);
  assert.deepEqual([...result], [128, 128, 128, 255]);
});

test("encodePng round-trips through pngjs", () => {
  const rgba = Buffer.from([255, 0, 0, 255, 0, 0, 255, 255]);
  const decoded = PNG.sync.read(encodePng(rgba, 2, 1));
  assert.equal(decoded.width, 2);
  assert.equal(decoded.height, 1);
  assert.deepEqual([...decoded.data], [...rgba]);
});
