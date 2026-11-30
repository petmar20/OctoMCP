import { readFileSync, existsSync } from "node:fs";

const DEFAULT_CONFIG_PATH = "C:\\ProgramData\\OctoMCP\\config.json";

/**
 * Settings come from the installer's config file, and environment variables override them.
 */
export function loadConfig() {
  const configPath = process.env.OCTOMCP_CONFIG || DEFAULT_CONFIG_PATH;

  let fileConfig = {};
  if (existsSync(configPath)) {
    fileConfig = JSON.parse(readFileSync(configPath, "utf8"));
  }

  return {
    vncHost: process.env.VNC_HOST || fileConfig.vncHost || "127.0.0.1",
    vncPort: Number(process.env.VNC_PORT || fileConfig.vncPort || 5900),
    vncPassword: process.env.VNC_PASSWORD || fileConfig.vncPassword || "",
    maxImageEdge: Number(process.env.OCTOMCP_MAX_IMAGE_EDGE || fileConfig.maxImageEdge || 1280),
  };
}
