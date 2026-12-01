#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { readFileSync } from "node:fs";
import { z } from "zod";
import { loadConfig } from "./config.js";
import { VncSession } from "./vnc.js";
import { runCommand } from "./command.js";
import { createActivityLog } from "./activity.js";

const config = loadConfig();
const vnc = new VncSession(config);
const activity = createActivityLog();

// The release build writes VERSION next to the server folder.
function readVersion() {
  try {
    return readFileSync(new URL("../../VERSION", import.meta.url), "utf8").trim();
  } catch {
    return "dev";
  }
}

const INSTRUCTIONS = `OctoMCP drives a Windows test machine so you can see its screen and use its keyboard, mouse and command line.

How this connection works, so you don't have to guess:

- This server was started by an SSH connection (sshd ran octomcp.cmd). It is not a background service and not the OctoMCP tray app.
- The test machine can be restarted. OpenSSH Server and TightVNC run as Windows services that start automatically, so after a restart the machine accepts SSH connections and shows its screen with no one signed in. Nothing needs to launch at sign-in, and the desktop shell (Explorer or a kiosk shell) does not matter. There is no tray app, Run key or scheduled task to repair.
- Your client normally connects through octomcp-connect, which reconnects on its own. While the machine restarts, tools fail with "The test machine isn't reachable"; wait about a minute and call them again. The session doesn't need restarting.
- Don't start octomcp.cmd or the server yourself over SSH: that doesn't connect it to you. If tools keep failing for several minutes after the machine is back, the client was probably set up with plain ssh instead of octomcp-connect, and the user needs to reconnect the MCP server.
- screenshot and the mouse and keyboard tools act on the physical console through the TightVNC service, so you see the real screen, including the sign-in screen and whatever shell is running. run_command runs in this SSH session, not on the desktop, so windows it opens do not appear on screen.`;

const server = new McpServer(
  { name: "octomcp", version: readVersion() },
  { instructions: INSTRUCTIONS },
);

const COORDINATE_NOTE = "Coordinates are pixels in the latest screenshot image.";
const screenshotOption = z
  .boolean()
  .default(false)
  .describe("Also return a screenshot taken after the action, instead of calling screenshot separately.");

async function screenshotContent(delayMs = 0) {
  const shot = await vnc.screenshot(delayMs);
  return [
    { type: "image", data: shot.png.toString("base64"), mimeType: "image/png" },
    {
      type: "text",
      text: `Image is ${shot.width}x${shot.height} (screen is ${shot.screenWidth}x${shot.screenHeight}). Use image coordinates for clicks.`,
    },
  ];
}

async function actionResult(message, withScreenshot) {
  const content = [{ type: "text", text: message }];
  if (withScreenshot) {
    content.push(...(await screenshotContent()));
  }
  return { content };
}

// What the OctoMCP window's activity list shows for each call.
function describeCall(name, args) {
  switch (name) {
    case "click":
      return `${args.button}${args.double ? " double" : ""} click at ${args.x},${args.y}`;
    case "move_mouse":
      return `to ${args.x},${args.y}`;
    case "drag":
      return `${args.fromX},${args.fromY} to ${args.toX},${args.toY}`;
    case "scroll":
      return `${args.direction} ${args.amount} at ${args.x},${args.y}`;
    case "type_text":
      return args.text;
    case "press_keys":
      return args.keys;
    case "run_command":
      return args.command;
    default:
      return "";
  }
}

function oneLine(text, maxLength = 160) {
  const flat = String(text).replace(/\s+/g, " ").trim();
  return flat.length > maxLength ? `${flat.slice(0, maxLength - 1)}…` : flat;
}

// Logs each call, and turns thrown errors into tool errors the agent can read instead of protocol failures.
function registerTool(name, definition, handler) {
  server.registerTool(name, definition, async (args) => {
    const id = activity.start(name, oneLine(describeCall(name, args)));
    try {
      const result = await handler(args);
      const firstText = result.content.find((item) => item.type === "text")?.text ?? "";
      activity.end(id, !result.isError, result.isError ? oneLine(firstText) : "");
      return result;
    } catch (error) {
      activity.end(id, false, oneLine(error.message));
      return { isError: true, content: [{ type: "text", text: error.message }] };
    }
  });
}

registerTool(
  "screenshot",
  {
    title: "Screenshot",
    description: "Capture the test machine's screen. Take one before clicking, and again after an action to see what changed.",
    inputSchema: {
      delayMs: z.number().int().min(0).max(60000).default(0).describe("Wait this long before capturing."),
    },
    annotations: { readOnlyHint: true },
  },
  async ({ delayMs }) => ({ content: await screenshotContent(delayMs) }),
);

registerTool(
  "click",
  {
    title: "Click",
    description: `Click the mouse. ${COORDINATE_NOTE}`,
    inputSchema: {
      x: z.number(),
      y: z.number(),
      button: z.enum(["left", "right", "middle"]).default("left"),
      double: z.boolean().default(false).describe("Double-click."),
      screenshot: screenshotOption,
    },
  },
  async ({ x, y, button, double, screenshot }) => {
    await vnc.click(x, y, button, double);
    return actionResult(`Clicked ${button}${double ? " (double)" : ""} at ${x},${y}.`, screenshot);
  },
);

registerTool(
  "move_mouse",
  {
    title: "Move mouse",
    description: `Move the pointer without clicking, for hover menus and tooltips. ${COORDINATE_NOTE}`,
    inputSchema: { x: z.number(), y: z.number(), screenshot: screenshotOption },
  },
  async ({ x, y, screenshot }) => {
    await vnc.moveMouse(x, y);
    return actionResult(`Pointer at ${x},${y}.`, screenshot);
  },
);

registerTool(
  "drag",
  {
    title: "Drag",
    description: `Hold the left button and drag from one point to another. ${COORDINATE_NOTE}`,
    inputSchema: {
      fromX: z.number(),
      fromY: z.number(),
      toX: z.number(),
      toY: z.number(),
      screenshot: screenshotOption,
    },
  },
  async ({ fromX, fromY, toX, toY, screenshot }) => {
    await vnc.drag(fromX, fromY, toX, toY);
    return actionResult(`Dragged from ${fromX},${fromY} to ${toX},${toY}.`, screenshot);
  },
);

registerTool(
  "scroll",
  {
    title: "Scroll",
    description: `Scroll the mouse wheel over a point. ${COORDINATE_NOTE}`,
    inputSchema: {
      x: z.number(),
      y: z.number(),
      direction: z.enum(["up", "down", "left", "right"]),
      amount: z.number().int().min(1).max(50).default(3).describe("Wheel notches."),
      screenshot: screenshotOption,
    },
  },
  async ({ x, y, direction, amount, screenshot }) => {
    await vnc.scroll(x, y, direction, amount);
    return actionResult(`Scrolled ${direction} ${amount} at ${x},${y}.`, screenshot);
  },
);

registerTool(
  "type_text",
  {
    title: "Type text",
    description: "Type text with the keyboard. A newline presses Enter.",
    inputSchema: { text: z.string().min(1), screenshot: screenshotOption },
  },
  async ({ text, screenshot }) => {
    await vnc.typeText(text);
    return actionResult(`Typed ${[...text].length} characters.`, screenshot);
  },
);

registerTool(
  "press_keys",
  {
    title: "Press keys",
    description:
      'Press a key or a combination, joined with "+". Examples: "enter", "alt+f4", "ctrl+alt+delete", "win+r", "ctrl+shift+esc".',
    inputSchema: { keys: z.string().min(1), screenshot: screenshotOption },
  },
  async ({ keys, screenshot }) => {
    await vnc.pressKeys(keys);
    return actionResult(`Pressed ${keys}.`, screenshot);
  },
);

registerTool(
  "run_command",
  {
    title: "Run command",
    description:
      "Run a command on the test machine as the SSH user and return its output. It runs in a background session, so windows it opens don't appear on the screen.",
    inputSchema: {
      command: z.string().min(1),
      shell: z.enum(["powershell", "cmd"]).default("powershell"),
      timeoutSeconds: z.number().int().min(1).max(3600).default(60),
    },
    annotations: { destructiveHint: true },
  },
  async ({ command, shell, timeoutSeconds }) => {
    const result = await runCommand(command, shell, timeoutSeconds);
    const lines = [`Exit code: ${result.exitCode}${result.timedOut ? ` (stopped after ${timeoutSeconds}s)` : ""}`];
    if (result.stdout) lines.push(`stdout:\n${result.stdout}`);
    if (result.stderr) lines.push(`stderr:\n${result.stderr}`);
    return { isError: result.exitCode !== 0, content: [{ type: "text", text: lines.join("\n\n") }] };
  },
);

await server.connect(new StdioServerTransport());

// Connect now so the first screenshot doesn't wait for the VNC handshake. Errors show up on first use.
vnc.ensureConnected().catch(() => {});
