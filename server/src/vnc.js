import { VncClient } from "@computernewb/nodejs-rfb";
import { fitSize, downscaleRgba, encodePng } from "./image.js";
import { keysymForChar, parseKeyCombo } from "./keys.js";

const CONNECT_TIMEOUT_MS = 15000;
const FRAME_TIMEOUT_MS = 5000;
const INPUT_DELAY_MS = 25;

const BUTTON_MASKS = { left: 1, middle: 2, right: 4 };
const SCROLL_MASKS = { up: 8, down: 16, left: 32, right: 64 };

// 32-bit little-endian RGBA, the layout the screenshot code reads.
const RGBA_FORMAT = {
  bitsPerPixel: 32,
  depth: 24,
  bigEndianFlag: 0,
  trueColorFlag: 1,
  redMax: 255,
  greenMax: 255,
  blueMax: 255,
  redShift: 0,
  greenShift: 8,
  blueShift: 16,
};

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * One VNC connection to the desktop, opened on first use and reopened if it drops.
 * Tool coordinates are in screenshot image space and are scaled up to screen pixels here.
 */
export class VncSession {
  constructor(config) {
    this.config = config;
    this.client = null;
    this.ready = null;
  }

  ensureConnected() {
    if (!this.ready) {
      this.ready = this.#connect().catch((error) => {
        this.#reset();
        throw error;
      });
    }
    return this.ready;
  }

  #connect() {
    return new Promise((resolve, reject) => {
      const client = new VncClient({ fps: 2 });
      this.client = client;

      const timer = setTimeout(() => {
        reject(new Error(`No answer from the VNC server at ${this.config.vncHost}:${this.config.vncPort}.`));
      }, CONNECT_TIMEOUT_MS);

      client.on("authError", () => {
        clearTimeout(timer);
        reject(new Error("The VNC server rejected the password."));
      });
      client.on("connectError", (error) => {
        clearTimeout(timer);
        reject(new Error(`Can't reach the VNC server: ${error.message}`));
      });
      client.on("closed", () => this.#reset());
      client.on("disconnected", () => this.#reset());

      // The library starts in the server's pixel format; switch to RGBA, then wait for a frame in it.
      client.once("firstFrameUpdate", () => {
        client.setPixelFormat(RGBA_FORMAT);
        client.requestFrameUpdate(true);
        client.once("frameUpdated", () => {
          clearTimeout(timer);
          resolve();
        });
      });

      client.connect({
        host: this.config.vncHost,
        port: this.config.vncPort,
        path: null,
        auth: { password: this.config.vncPassword },
      });
    });
  }

  #reset() {
    if (this.client) {
      this.client.removeAllListeners();
      try {
        this.client.disconnect();
      } catch {
        // Already closed.
      }
    }
    this.client = null;
    this.ready = null;
  }

  #imageSize() {
    return fitSize(this.client.clientWidth, this.client.clientHeight, this.config.maxImageEdge);
  }

  #toScreen(x, y) {
    const image = this.#imageSize();
    const screenX = Math.round((x * this.client.clientWidth) / image.width);
    const screenY = Math.round((y * this.client.clientHeight) / image.height);
    return {
      x: Math.min(Math.max(screenX, 0), this.client.clientWidth - 1),
      y: Math.min(Math.max(screenY, 0), this.client.clientHeight - 1),
    };
  }

  #waitForFrame() {
    return new Promise((resolve) => {
      const timer = setTimeout(resolve, FRAME_TIMEOUT_MS);
      this.client.once("frameUpdated", () => {
        clearTimeout(timer);
        resolve();
      });
    });
  }

  async screenshot(delayMs = 0) {
    await this.ensureConnected();
    if (delayMs > 0) await sleep(delayMs);

    const frame = this.#waitForFrame();
    this.client.requestFrameUpdate(true);
    await frame;

    const screenWidth = this.client.clientWidth;
    const screenHeight = this.client.clientHeight;
    const image = this.#imageSize();
    const rgba = downscaleRgba(this.client.fb, screenWidth, screenHeight, image.width, image.height);

    return {
      png: encodePng(rgba, image.width, image.height),
      width: image.width,
      height: image.height,
      screenWidth,
      screenHeight,
    };
  }

  async moveMouse(x, y) {
    await this.ensureConnected();
    const point = this.#toScreen(x, y);
    this.client.sendPointerEvent(point.x, point.y, 0);
    await sleep(INPUT_DELAY_MS);
  }

  async click(x, y, button = "left", double = false) {
    await this.ensureConnected();
    const point = this.#toScreen(x, y);
    const mask = BUTTON_MASKS[button];
    const clicks = double ? 2 : 1;

    this.client.sendPointerEvent(point.x, point.y, 0);
    await sleep(INPUT_DELAY_MS);
    for (let i = 0; i < clicks; i++) {
      this.client.sendPointerEvent(point.x, point.y, mask);
      await sleep(INPUT_DELAY_MS);
      this.client.sendPointerEvent(point.x, point.y, 0);
      await sleep(INPUT_DELAY_MS);
    }
  }

  async drag(fromX, fromY, toX, toY) {
    await this.ensureConnected();
    const from = this.#toScreen(fromX, fromY);
    const to = this.#toScreen(toX, toY);
    const steps = 20;

    this.client.sendPointerEvent(from.x, from.y, 0);
    await sleep(INPUT_DELAY_MS);
    this.client.sendPointerEvent(from.x, from.y, BUTTON_MASKS.left);
    await sleep(INPUT_DELAY_MS);
    for (let step = 1; step <= steps; step++) {
      const x = Math.round(from.x + ((to.x - from.x) * step) / steps);
      const y = Math.round(from.y + ((to.y - from.y) * step) / steps);
      this.client.sendPointerEvent(x, y, BUTTON_MASKS.left);
      await sleep(INPUT_DELAY_MS);
    }
    this.client.sendPointerEvent(to.x, to.y, 0);
    await sleep(INPUT_DELAY_MS);
  }

  async scroll(x, y, direction, amount) {
    await this.ensureConnected();
    const point = this.#toScreen(x, y);
    const mask = SCROLL_MASKS[direction];

    for (let i = 0; i < amount; i++) {
      this.client.sendPointerEvent(point.x, point.y, mask);
      await sleep(INPUT_DELAY_MS);
      this.client.sendPointerEvent(point.x, point.y, 0);
      await sleep(INPUT_DELAY_MS);
    }
  }

  async pressKeys(combo) {
    const keysyms = parseKeyCombo(combo);
    await this.ensureConnected();

    for (const keysym of keysyms) {
      this.client.sendKeyEvent(keysym, true);
      await sleep(INPUT_DELAY_MS);
    }
    for (const keysym of [...keysyms].reverse()) {
      this.client.sendKeyEvent(keysym, false);
      await sleep(INPUT_DELAY_MS);
    }
  }

  async typeText(text) {
    await this.ensureConnected();
    for (const char of text) {
      const keysym = keysymForChar(char);
      this.client.sendKeyEvent(keysym, true);
      await sleep(INPUT_DELAY_MS);
      this.client.sendKeyEvent(keysym, false);
      await sleep(INPUT_DELAY_MS);
    }
  }
}
