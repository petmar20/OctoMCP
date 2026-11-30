import { RfbClient } from "./rfb.js";
import { fitSize, downscaleRgba, encodePng } from "./image.js";
import { keysymForChar, parseKeyCombo } from "./keys.js";

// Give the desktop this long to react to input before a screenshot.
const SETTLE_AFTER_INPUT_MS = 150;
const POINTER_GAP_MS = 10;
// Typing pauses briefly after each batch, so a long text doesn't flood the target app's input queue.
const TYPING_BATCH = 32;
const TYPING_BATCH_GAP_MS = 10;
const DRAG_STEPS = 10;
const DRAG_STEP_MS = 15;

const BUTTON_MASKS = { left: 1, middle: 2, right: 4 };
const SCROLL_MASKS = { up: 8, down: 16, left: 32, right: 64 };

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * The desktop behind one VNC connection, opened on first use and reopened if it drops.
 * Tool coordinates are in screenshot image space and are scaled up to screen pixels here.
 */
export class VncSession {
  constructor(config) {
    this.config = config;
    this.client = null;
    this.connecting = null;
    this.lastInputAt = 0;
  }

  async ensureConnected() {
    if (this.client && !this.client.closed) return this.client;

    this.connecting ??= RfbClient.connect({
      host: this.config.vncHost,
      port: this.config.vncPort,
      password: this.config.vncPassword,
    }).finally(() => {
      this.connecting = null;
    });

    this.client = await this.connecting;
    return this.client;
  }

  #imageSize(client) {
    return fitSize(client.width, client.height, this.config.maxImageEdge);
  }

  #toScreen(client, x, y) {
    const image = this.#imageSize(client);
    const screenX = Math.round((x * client.width) / image.width);
    const screenY = Math.round((y * client.height) / image.height);
    return {
      x: Math.min(Math.max(screenX, 0), client.width - 1),
      y: Math.min(Math.max(screenY, 0), client.height - 1),
    };
  }

  async screenshot(delayMs = 0) {
    const client = await this.ensureConnected();
    const untilSettled = this.lastInputAt + SETTLE_AFTER_INPUT_MS - Date.now();
    const wait = Math.max(delayMs, untilSettled);
    if (wait > 0) await sleep(wait);

    await client.refresh();
    if (client.closed) throw new Error("The VNC connection closed. Try again.");

    const image = this.#imageSize(client);
    let pixels = client.framebuffer;
    if (image.width !== client.width || image.height !== client.height) {
      pixels = downscaleRgba(pixels, client.width, client.height, image.width, image.height);
    }

    return {
      png: encodePng(pixels, image.width, image.height),
      width: image.width,
      height: image.height,
      screenWidth: client.width,
      screenHeight: client.height,
    };
  }

  #inputDone() {
    this.lastInputAt = Date.now();
  }

  async moveMouse(x, y) {
    const client = await this.ensureConnected();
    const point = this.#toScreen(client, x, y);
    client.sendPointer(point.x, point.y, 0);
    this.#inputDone();
  }

  async click(x, y, button = "left", double = false) {
    const client = await this.ensureConnected();
    const point = this.#toScreen(client, x, y);
    const mask = BUTTON_MASKS[button];

    client.sendPointer(point.x, point.y, 0);
    for (let i = 0; i < (double ? 2 : 1); i++) {
      await sleep(POINTER_GAP_MS);
      client.sendPointer(point.x, point.y, mask);
      await sleep(POINTER_GAP_MS);
      client.sendPointer(point.x, point.y, 0);
    }
    this.#inputDone();
  }

  async drag(fromX, fromY, toX, toY) {
    const client = await this.ensureConnected();
    const from = this.#toScreen(client, fromX, fromY);
    const to = this.#toScreen(client, toX, toY);
    const left = BUTTON_MASKS.left;

    client.sendPointer(from.x, from.y, 0);
    await sleep(POINTER_GAP_MS);
    client.sendPointer(from.x, from.y, left);
    for (let step = 1; step <= DRAG_STEPS; step++) {
      await sleep(DRAG_STEP_MS);
      const x = Math.round(from.x + ((to.x - from.x) * step) / DRAG_STEPS);
      const y = Math.round(from.y + ((to.y - from.y) * step) / DRAG_STEPS);
      client.sendPointer(x, y, left);
    }
    await sleep(POINTER_GAP_MS);
    client.sendPointer(to.x, to.y, 0);
    this.#inputDone();
  }

  async scroll(x, y, direction, amount) {
    const client = await this.ensureConnected();
    const point = this.#toScreen(client, x, y);
    const mask = SCROLL_MASKS[direction];

    client.sendPointer(point.x, point.y, 0);
    for (let i = 0; i < amount; i++) {
      client.sendPointer(point.x, point.y, mask);
      client.sendPointer(point.x, point.y, 0);
      await sleep(POINTER_GAP_MS);
    }
    this.#inputDone();
  }

  async pressKeys(combo) {
    const keysyms = parseKeyCombo(combo);
    const client = await this.ensureConnected();

    for (const keysym of keysyms) {
      client.sendKey(keysym, true);
    }
    await sleep(POINTER_GAP_MS);
    for (const keysym of [...keysyms].reverse()) {
      client.sendKey(keysym, false);
    }
    this.#inputDone();
  }

  async typeText(text) {
    const client = await this.ensureConnected();
    const chars = [...text];
    for (let i = 0; i < chars.length; i++) {
      const keysym = keysymForChar(chars[i]);
      client.sendKey(keysym, true);
      client.sendKey(keysym, false);
      if ((i + 1) % TYPING_BATCH === 0) await sleep(TYPING_BATCH_GAP_MS);
    }
    this.#inputDone();
  }
}
