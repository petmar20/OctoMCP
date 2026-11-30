import { test } from "node:test";
import assert from "node:assert/strict";
import { PNG } from "pngjs";
import { RfbClient } from "../src/rfb.js";
import { VncSession } from "../src/vnc.js";
import { startFakeVncServer } from "./fake-vnc-server.js";

const PASSWORD = "secret12";

function pixelAt(client, x, y) {
  const offset = (y * client.width + x) * 4;
  return [...client.framebuffer.subarray(offset, offset + 3)];
}

const nextUpdate = (client) => new Promise((resolve) => client.once("update", resolve));

test("connects, asks for Raw and CopyRect, and gets correct colors", async (t) => {
  const server = await startFakeVncServer({ width: 64, height: 48, password: PASSWORD });
  t.after(() => server.close());
  server.fillRect(10, 10, 5, 5, [200, 100, 50]);

  const client = await RfbClient.connect({ host: "127.0.0.1", port: server.port, password: PASSWORD });
  t.after(() => client.close());
  await nextUpdate(client);

  assert.deepEqual(server.state.encodings, [1, 0, -223]);
  assert.equal(client.width, 64);
  assert.equal(client.height, 48);
  assert.deepEqual(pixelAt(client, 12, 12), [200, 100, 50]);
  assert.deepEqual(pixelAt(client, 0, 0), [0, 0, 0]);
});

test("a wrong password is rejected with a clear message", async (t) => {
  const server = await startFakeVncServer({ width: 8, height: 8, password: PASSWORD });
  t.after(() => server.close());

  await assert.rejects(
    RfbClient.connect({ host: "127.0.0.1", port: server.port, password: "wrong" }),
    /rejected the password/,
  );
});

test("an unreachable server gives a clear message", async () => {
  await assert.rejects(RfbClient.connect({ host: "127.0.0.1", port: 1, password: "" }), /Can't reach the VNC server/);
});

test("screen changes arrive without asking, through the open incremental request", async (t) => {
  const server = await startFakeVncServer({ width: 32, height: 32, password: PASSWORD });
  t.after(() => server.close());
  const client = await RfbClient.connect({ host: "127.0.0.1", port: server.port, password: PASSWORD });
  t.after(() => client.close());
  await nextUpdate(client);

  const update = nextUpdate(client);
  server.fillRect(0, 0, 4, 4, [1, 2, 3]);
  await update;
  assert.deepEqual(pixelAt(client, 1, 1), [1, 2, 3]);
});

test("CopyRect moves pixels, including overlapping areas", async (t) => {
  const server = await startFakeVncServer({ width: 32, height: 32, password: PASSWORD });
  t.after(() => server.close());
  server.fillRect(0, 0, 8, 8, [255, 0, 0]);
  const client = await RfbClient.connect({ host: "127.0.0.1", port: server.port, password: PASSWORD });
  t.after(() => client.close());
  await nextUpdate(client);

  const update = nextUpdate(client);
  server.copyRect(0, 0, 4, 4, 8, 8);
  await update;
  assert.deepEqual(pixelAt(client, 11, 11), [255, 0, 0]);
  assert.deepEqual(pixelAt(client, 2, 2), [255, 0, 0]);
  assert.deepEqual(pixelAt(client, 12, 12), [0, 0, 0]);
});

test("session screenshot is scaled, colored correctly and quick", async (t) => {
  const server = await startFakeVncServer({ width: 1920, height: 1080, password: PASSWORD });
  t.after(() => server.close());
  server.fillRect(900, 500, 120, 80, [0, 128, 255]);

  const session = new VncSession({ vncHost: "127.0.0.1", vncPort: server.port, vncPassword: PASSWORD, maxImageEdge: 1280 });
  t.after(() => session.client?.close());
  await session.ensureConnected();
  await session.screenshot();

  const runs = 5;
  const started = performance.now();
  let shot;
  for (let i = 0; i < runs; i++) shot = await session.screenshot();
  const averageMs = (performance.now() - started) / runs;
  t.diagnostic(`1920x1080 screenshot: ${averageMs.toFixed(0)} ms on average`);

  assert.equal(shot.width, 1280);
  assert.equal(shot.height, 720);
  const image = PNG.sync.read(shot.png);
  // Image point 640,360 is screen point 960,540, inside the painted rectangle.
  const offset = (360 * image.width + 640) * 4;
  assert.deepEqual([...image.data.subarray(offset, offset + 3)], [0, 128, 255]);
  assert.ok(averageMs < 1000, `screenshot took ${averageMs} ms`);
});

test("clicks and keys reach the server, scaled to screen pixels", async (t) => {
  const server = await startFakeVncServer({ width: 1920, height: 1080, password: PASSWORD });
  t.after(() => server.close());
  const session = new VncSession({ vncHost: "127.0.0.1", vncPort: server.port, vncPassword: PASSWORD, maxImageEdge: 1280 });
  t.after(() => session.client?.close());

  await session.click(640, 360, "right");
  await session.pressKeys("ctrl+c");
  await session.typeText("Hi");
  await new Promise((resolve) => setTimeout(resolve, 100));

  assert.deepEqual(server.state.pointers, [
    { mask: 0, x: 960, y: 540 },
    { mask: 4, x: 960, y: 540 },
    { mask: 0, x: 960, y: 540 },
  ]);
  assert.deepEqual(server.state.keys, [
    { keysym: 0xffe3, down: true },
    { keysym: 0x63, down: true },
    { keysym: 0x63, down: false },
    { keysym: 0xffe3, down: false },
    { keysym: 0x48, down: true },
    { keysym: 0x48, down: false },
    { keysym: 0x69, down: true },
    { keysym: 0x69, down: false },
  ]);
});

test("the session reconnects after the connection drops", async (t) => {
  const server = await startFakeVncServer({ width: 16, height: 16, password: PASSWORD });
  t.after(() => server.close());
  const session = new VncSession({ vncHost: "127.0.0.1", vncPort: server.port, vncPassword: PASSWORD, maxImageEdge: 1280 });
  t.after(() => session.client?.close());

  const first = await session.ensureConnected();
  server.state.socket.destroy();
  await new Promise((resolve) => first.once("close", resolve));

  const second = await session.ensureConnected();
  assert.notEqual(first, second);
  assert.equal(second.closed, false);
});
