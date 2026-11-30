import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, writeFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createActivityLog } from "../src/activity.js";

test("logs a start and an end line per call, with a shared id", () => {
  const path = join(mkdtempSync(join(tmpdir(), "octomcp-")), "activity.jsonl");
  const log = createActivityLog(path);

  const id = log.start("click", "left click at 1,2");
  log.end(id, false, "Can't reach the VNC server");

  const [start, end] = readFileSync(path, "utf8").trim().split("\n").map((line) => JSON.parse(line));
  assert.equal(start.event, "start");
  assert.equal(start.tool, "click");
  assert.equal(start.detail, "left click at 1,2");
  assert.equal(end.event, "end");
  assert.equal(end.id, start.id);
  assert.equal(end.ok, false);
  assert.equal(end.message, "Can't reach the VNC server");
});

test("a missing activity folder turns logging off quietly", () => {
  const log = createActivityLog(join(tmpdir(), "no-such-folder-octomcp", "activity.jsonl"));
  assert.doesNotThrow(() => log.end(log.start("screenshot", ""), true));
});

test("a log over 1 MB is moved aside on startup", () => {
  const dir = mkdtempSync(join(tmpdir(), "octomcp-"));
  const path = join(dir, "activity.jsonl");
  writeFileSync(path, "x".repeat(1024 * 1024 + 1));

  createActivityLog(path);
  assert.equal(existsSync(path), false);
  assert.equal(existsSync(join(dir, "activity.old.jsonl")), true);
});
