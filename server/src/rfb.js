import net from "node:net";
import { EventEmitter } from "node:events";
import des from "des.js";

// A small VNC (RFB, RFC 6143) client. It only asks for Raw and CopyRect updates:
// over localhost, plain pixel copies are faster than decompressing.

const SECURITY_NONE = 1;
const SECURITY_VNC = 2;

const ENCODING_RAW = 0;
const ENCODING_COPY_RECT = 1;
const ENCODING_DESKTOP_SIZE = -223;

const CONNECT_TIMEOUT_MS = 10000;
const BYTES_PER_PIXEL = 4;

/**
 * Collects socket data and hands out exact-length reads.
 */
export class SocketReader {
  constructor(socket) {
    this.chunks = [];
    this.length = 0;
    this.waiting = null;
    this.error = null;

    socket.on("data", (chunk) => {
      this.chunks.push(chunk);
      this.length += chunk.length;
      this.#wake();
    });
    socket.on("close", () => {
      this.error ??= new Error("The VNC connection closed.");
      this.#wake();
    });
    socket.on("error", (error) => {
      this.error = error;
      this.#wake();
    });
  }

  #wake() {
    const resolve = this.waiting;
    this.waiting = null;
    resolve?.();
  }

  async read(size) {
    while (this.length < size) {
      if (this.error) throw this.error;
      await new Promise((resolve) => (this.waiting = resolve));
    }
    return this.#take(size);
  }

  #take(size) {
    if (size === 0) return Buffer.alloc(0);

    const first = this.chunks[0];
    if (first.length >= size) {
      this.#consume(size);
      return first.subarray(0, size);
    }

    const result = Buffer.allocUnsafe(size);
    let filled = 0;
    while (filled < size) {
      const chunk = this.chunks[0];
      const count = Math.min(chunk.length, size - filled);
      chunk.copy(result, filled, 0, count);
      filled += count;
      this.#consume(count);
    }
    return result;
  }

  #consume(count) {
    const chunk = this.chunks[0];
    if (count === chunk.length) {
      this.chunks.shift();
    } else {
      this.chunks[0] = chunk.subarray(count);
    }
    this.length -= count;
  }

  async readU8() {
    return (await this.read(1)).readUInt8(0);
  }

  async readU16() {
    return (await this.read(2)).readUInt16BE(0);
  }

  async readU32() {
    return (await this.read(4)).readUInt32BE(0);
  }

  async readS32() {
    return (await this.read(4)).readInt32BE(0);
  }

  async readString() {
    const length = await this.readU32();
    return (await this.read(length)).toString("latin1");
  }
}

/**
 * The 16-byte answer to a VNC password challenge: DES with the password as key, each key byte bit-reversed.
 */
export function vncAuthResponse(password, challenge) {
  const key = Buffer.alloc(8);
  Buffer.from(password, "latin1").copy(key, 0, 0, 8);
  for (let i = 0; i < 8; i++) {
    let reversed = 0;
    for (let bit = 0; bit < 8; bit++) {
      if (key[i] & (1 << bit)) reversed |= 1 << (7 - bit);
    }
    key[i] = reversed;
  }
  const cipher = des.DES.create({ type: "encrypt", key: [...key] });
  return Buffer.from(cipher.update([...challenge]));
}

/**
 * One connection to a VNC server. `framebuffer` always holds the latest screen as RGBX bytes.
 * Emits "update" after each screen update and "close" when the connection ends.
 */
export class RfbClient extends EventEmitter {
  static connect({ host, port, password }) {
    return new Promise((resolve, reject) => {
      const socket = net.connect({ host, port });
      socket.setNoDelay(true);
      const client = new RfbClient(socket);

      const timer = setTimeout(() => {
        socket.destroy();
        reject(new Error(`No answer from the VNC server at ${host}:${port}.`));
      }, CONNECT_TIMEOUT_MS);

      client
        .#handshake(password)
        .then(() => {
          clearTimeout(timer);
          client.#readMessages();
          client.requestUpdate(false);
          resolve(client);
        })
        .catch((error) => {
          clearTimeout(timer);
          socket.destroy();
          if (error.code === "ECONNREFUSED") {
            reject(new Error(`Can't reach the VNC server at ${host}:${port}. Is TightVNC running?`));
          } else {
            reject(error);
          }
        });
    });
  }

  constructor(socket) {
    super();
    this.socket = socket;
    this.reader = new SocketReader(socket);
    this.width = 0;
    this.height = 0;
    this.framebuffer = Buffer.alloc(0);
    this.closed = false;
    socket.on("close", () => this.close());
  }

  async #handshake(password) {
    const reader = this.reader;

    const serverVersion = (await reader.read(12)).toString("latin1");
    const match = /^RFB (\d{3})\.(\d{3})\n$/.exec(serverVersion);
    if (!match) throw new Error("That port isn't a VNC server.");
    const serverMinor = Number(match[1]) > 3 ? 8 : Number(match[2]);
    const minor = serverMinor >= 8 ? 8 : serverMinor === 7 ? 7 : 3;
    this.socket.write(`RFB 003.00${minor}\n`);

    let securityType;
    if (minor === 3) {
      securityType = await reader.readU32();
      if (securityType === 0) throw new Error(`The VNC server refused the connection: ${await reader.readString()}`);
    } else {
      const count = await reader.readU8();
      if (count === 0) throw new Error(`The VNC server refused the connection: ${await reader.readString()}`);
      const offered = [...(await reader.read(count))];
      if (offered.includes(SECURITY_VNC) && (password || !offered.includes(SECURITY_NONE))) {
        securityType = SECURITY_VNC;
      } else if (offered.includes(SECURITY_NONE)) {
        securityType = SECURITY_NONE;
      } else {
        throw new Error(`The VNC server needs a login type OctoMCP doesn't support (${offered.join(", ")}).`);
      }
      this.socket.write(Buffer.from([securityType]));
    }

    if (securityType === SECURITY_VNC) {
      const challenge = await reader.read(16);
      this.socket.write(vncAuthResponse(password, challenge));
    }
    if (securityType === SECURITY_VNC || minor === 8) {
      const result = await reader.readU32();
      if (result !== 0) {
        if (minor === 8) await reader.readString();
        throw new Error("The VNC server rejected the password.");
      }
    }

    // Shared session, so a person watching in a VNC viewer isn't disconnected.
    this.socket.write(Buffer.from([1]));

    const width = await reader.readU16();
    const height = await reader.readU16();
    await reader.read(16); // The server's pixel format; replaced below.
    await reader.readString(); // Desktop name.
    this.#resize(width, height);

    this.#sendPixelFormat();
    this.#sendEncodings([ENCODING_COPY_RECT, ENCODING_RAW, ENCODING_DESKTOP_SIZE]);
  }

  // 32-bit little-endian with red in the low byte, so each pixel arrives as R, G, B, unused.
  #sendPixelFormat() {
    const message = Buffer.alloc(20);
    message.writeUInt8(0, 0);
    message.writeUInt8(32, 4); // bits per pixel
    message.writeUInt8(24, 5); // depth
    message.writeUInt8(0, 6); // little-endian
    message.writeUInt8(1, 7); // true colour
    message.writeUInt16BE(255, 8);
    message.writeUInt16BE(255, 10);
    message.writeUInt16BE(255, 12);
    message.writeUInt8(0, 14); // red shift
    message.writeUInt8(8, 15); // green shift
    message.writeUInt8(16, 16); // blue shift
    this.socket.write(message);
  }

  #sendEncodings(encodings) {
    const message = Buffer.alloc(4 + encodings.length * 4);
    message.writeUInt8(2, 0);
    message.writeUInt16BE(encodings.length, 2);
    encodings.forEach((encoding, i) => message.writeInt32BE(encoding, 4 + i * 4));
    this.socket.write(message);
  }

  #resize(width, height) {
    this.width = width;
    this.height = height;
    this.framebuffer = Buffer.alloc(width * height * BYTES_PER_PIXEL);
  }

  async #readMessages() {
    const reader = this.reader;
    try {
      for (;;) {
        const type = await reader.readU8();
        if (type === 0) {
          await this.#readFramebufferUpdate();
        } else if (type === 1) {
          // Colour map entries; unused in true colour.
          await reader.read(3);
          const count = await reader.readU16();
          await reader.read(count * 6);
        } else if (type === 2) {
          // Bell.
        } else if (type === 3) {
          // Server clipboard text.
          await reader.read(3);
          await reader.readString();
        } else {
          throw new Error(`Unknown message ${type} from the VNC server.`);
        }
      }
    } catch (error) {
      this.close(error);
    }
  }

  async #readFramebufferUpdate() {
    const reader = this.reader;
    await reader.read(1);
    const rectangles = await reader.readU16();
    let resized = false;

    for (let i = 0; i < rectangles; i++) {
      const x = await reader.readU16();
      const y = await reader.readU16();
      const width = await reader.readU16();
      const height = await reader.readU16();
      const encoding = await reader.readS32();

      if (encoding === ENCODING_RAW) {
        const pixels = await reader.read(width * height * BYTES_PER_PIXEL);
        this.#writePixels(pixels, x, y, width, height);
      } else if (encoding === ENCODING_COPY_RECT) {
        const sourceX = await reader.readU16();
        const sourceY = await reader.readU16();
        this.#copyRect(sourceX, sourceY, x, y, width, height);
      } else if (encoding === ENCODING_DESKTOP_SIZE) {
        this.#resize(width, height);
        resized = true;
      } else {
        throw new Error(`The VNC server sent encoding ${encoding}, which wasn't requested.`);
      }
    }

    this.emit("update");
    // Keep one request open so the server pushes changes as they happen. After a resize, ask for everything.
    this.requestUpdate(!resized);
  }

  #writePixels(pixels, x, y, width, height) {
    const rowBytes = Math.min(width, this.width - x) * BYTES_PER_PIXEL;
    for (let row = 0; row < height && y + row < this.height; row++) {
      const sourceStart = row * width * BYTES_PER_PIXEL;
      const targetStart = ((y + row) * this.width + x) * BYTES_PER_PIXEL;
      pixels.copy(this.framebuffer, targetStart, sourceStart, sourceStart + rowBytes);
    }
  }

  #copyRect(sourceX, sourceY, x, y, width, height) {
    // Copy out first, since the source and target areas can overlap.
    const block = Buffer.allocUnsafe(width * height * BYTES_PER_PIXEL);
    for (let row = 0; row < height; row++) {
      const sourceStart = ((sourceY + row) * this.width + sourceX) * BYTES_PER_PIXEL;
      this.framebuffer.copy(block, row * width * BYTES_PER_PIXEL, sourceStart, sourceStart + width * BYTES_PER_PIXEL);
    }
    this.#writePixels(block, x, y, width, height);
  }

  requestUpdate(incremental) {
    if (this.closed) return;
    const message = Buffer.alloc(10);
    message.writeUInt8(3, 0);
    message.writeUInt8(incremental ? 1 : 0, 1);
    message.writeUInt16BE(this.width, 6);
    message.writeUInt16BE(this.height, 8);
    this.socket.write(message);
  }

  /**
   * Asks for the whole screen, then resolves once updates stop arriving for quietMs.
   */
  refresh({ quietMs = 50, timeoutMs = 2000 } = {}) {
    return new Promise((resolve) => {
      let quietTimer = null;
      const finish = () => {
        clearTimeout(quietTimer);
        clearTimeout(limitTimer);
        this.off("update", onUpdate);
        this.off("close", finish);
        resolve();
      };
      const onUpdate = () => {
        clearTimeout(quietTimer);
        quietTimer = setTimeout(finish, quietMs);
      };
      const limitTimer = setTimeout(finish, timeoutMs);

      this.on("update", onUpdate);
      this.once("close", finish);
      this.requestUpdate(false);
    });
  }

  sendPointer(x, y, buttonMask) {
    if (this.closed) return;
    const message = Buffer.alloc(6);
    message.writeUInt8(5, 0);
    message.writeUInt8(buttonMask, 1);
    message.writeUInt16BE(x, 2);
    message.writeUInt16BE(y, 4);
    this.socket.write(message);
  }

  sendKey(keysym, down) {
    if (this.closed) return;
    const message = Buffer.alloc(8);
    message.writeUInt8(4, 0);
    message.writeUInt8(down ? 1 : 0, 1);
    message.writeUInt32BE(keysym, 4);
    this.socket.write(message);
  }

  close(error) {
    if (this.closed) return;
    this.closed = true;
    this.socket.destroy();
    this.emit("close", error);
  }
}
