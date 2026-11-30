import net from "node:net";
import { SocketReader, vncAuthResponse } from "../src/rfb.js";

/**
 * A minimal RFB 3.8 server for tests. The screen is an RGB buffer; updates are sent as Raw
 * in whatever pixel format the client asked for. Incremental requests wait for a change, like real servers.
 */
export async function startFakeVncServer({ width, height, password }) {
  const state = {
    width,
    height,
    screen: Buffer.alloc(width * height * 3),
    keys: [],
    pointers: [],
    encodings: null,
    pixelFormat: null,
    socket: null,
    pendingIncremental: false,
    dirty: false,
    framesSent: 0,
  };

  function encodePixels(x, y, w, h) {
    const format = state.pixelFormat;
    const out = Buffer.alloc(w * h * 4);
    for (let row = 0; row < h; row++) {
      for (let col = 0; col < w; col++) {
        const source = ((y + row) * state.width + x + col) * 3;
        const value =
          ((state.screen[source] << format.redShift) |
            (state.screen[source + 1] << format.greenShift) |
            (state.screen[source + 2] << format.blueShift)) >>>
          0;
        const target = (row * w + col) * 4;
        if (format.bigEndian) out.writeUInt32BE(value, target);
        else out.writeUInt32LE(value, target);
      }
    }
    return out;
  }

  function sendFullScreen() {
    const header = Buffer.alloc(4 + 12);
    header.writeUInt8(0, 0);
    header.writeUInt16BE(1, 2);
    header.writeUInt16BE(0, 4);
    header.writeUInt16BE(0, 6);
    header.writeUInt16BE(state.width, 8);
    header.writeUInt16BE(state.height, 10);
    header.writeInt32BE(0, 12);
    state.socket.write(Buffer.concat([header, encodePixels(0, 0, state.width, state.height)]));
    state.framesSent++;
    state.dirty = false;
    state.pendingIncremental = false;
  }

  async function handleClient(socket) {
    state.socket = socket;
    const reader = new SocketReader(socket);
    try {
      socket.write("RFB 003.008\n");
      await reader.read(12);
      socket.write(Buffer.from([1, 2]));
      await reader.readU8();

      const challenge = Buffer.from("0123456789abcdef");
      socket.write(challenge);
      const response = await reader.read(16);
      if (!response.equals(vncAuthResponse(password, challenge))) {
        const reason = Buffer.from("Authentication failed");
        const failure = Buffer.alloc(8);
        failure.writeUInt32BE(1, 0);
        failure.writeUInt32BE(reason.length, 4);
        socket.end(Buffer.concat([failure, reason]));
        return;
      }
      socket.write(Buffer.from([0, 0, 0, 0]));
      await reader.readU8();

      const name = Buffer.from("fake");
      const init = Buffer.alloc(24);
      init.writeUInt16BE(state.width, 0);
      init.writeUInt16BE(state.height, 2);
      // Server default: 32bpp little-endian BGRX, like TightVNC.
      Buffer.from([32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]).copy(init, 4);
      init.writeUInt32BE(name.length, 20);
      socket.write(Buffer.concat([init, name]));

      for (;;) {
        const type = await reader.readU8();
        if (type === 0) {
          const message = await reader.read(19);
          state.pixelFormat = {
            bitsPerPixel: message[3],
            bigEndian: message[5] === 1,
            redShift: message[13],
            greenShift: message[14],
            blueShift: message[15],
          };
        } else if (type === 2) {
          await reader.read(1);
          const count = await reader.readU16();
          state.encodings = [];
          for (let i = 0; i < count; i++) state.encodings.push(await reader.readS32());
        } else if (type === 3) {
          const message = await reader.read(9);
          const incremental = message[0] === 1;
          if (!incremental || state.dirty) sendFullScreen();
          else state.pendingIncremental = true;
        } else if (type === 4) {
          const message = await reader.read(7);
          state.keys.push({ keysym: message.readUInt32BE(3), down: message[0] === 1 });
        } else if (type === 5) {
          const message = await reader.read(5);
          state.pointers.push({ mask: message[0], x: message.readUInt16BE(1), y: message.readUInt16BE(3) });
        } else {
          throw new Error(`Unexpected client message ${type}`);
        }
      }
    } catch {
      socket.destroy();
    }
  }

  const server = net.createServer(handleClient);
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));

  return {
    state,
    port: server.address().port,

    /** Paints a rectangle on the fake screen and pushes it if the client is waiting. */
    fillRect(x, y, w, h, [r, g, b]) {
      for (let row = y; row < y + h; row++) {
        for (let col = x; col < x + w; col++) {
          const offset = (row * state.width + col) * 3;
          state.screen[offset] = r;
          state.screen[offset + 1] = g;
          state.screen[offset + 2] = b;
        }
      }
      state.dirty = true;
      if (state.pendingIncremental) sendFullScreen();
    },

    /** Sends a CopyRect update and applies the same copy to the fake screen. */
    copyRect(sourceX, sourceY, x, y, w, h) {
      const copy = Buffer.alloc(w * h * 3);
      for (let row = 0; row < h; row++) {
        state.screen.copy(copy, row * w * 3, ((sourceY + row) * state.width + sourceX) * 3, ((sourceY + row) * state.width + sourceX + w) * 3);
      }
      for (let row = 0; row < h; row++) {
        copy.copy(state.screen, ((y + row) * state.width + x) * 3, row * w * 3, (row + 1) * w * 3);
      }
      const message = Buffer.alloc(4 + 12 + 4);
      message.writeUInt16BE(1, 2);
      message.writeUInt16BE(x, 4);
      message.writeUInt16BE(y, 6);
      message.writeUInt16BE(w, 8);
      message.writeUInt16BE(h, 10);
      message.writeInt32BE(1, 12);
      message.writeUInt16BE(sourceX, 16);
      message.writeUInt16BE(sourceY, 18);
      state.socket.write(message);
    },

    close() {
      state.socket?.destroy();
      return new Promise((resolve) => server.close(resolve));
    },
  };
}
