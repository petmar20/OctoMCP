import { appendFileSync, statSync, renameSync } from "node:fs";

const DEFAULT_PATH = "C:\\ProgramData\\OctoMCP\\activity\\activity.jsonl";
const MAX_BYTES = 1024 * 1024;

/**
 * Logs each tool call as JSON lines (one when it starts, one when it ends) for the OctoMCP window.
 * If the activity folder doesn't exist, as in development, logging is off.
 */
export function createActivityLog(path = process.env.OCTOMCP_ACTIVITY_LOG || DEFAULT_PATH) {
  try {
    if (statSync(path).size > MAX_BYTES) {
      renameSync(path, path.replace(/\.jsonl$/, ".old.jsonl"));
    }
  } catch {
    // No log yet.
  }

  let lastId = 0;

  function write(entry) {
    try {
      appendFileSync(path, `${JSON.stringify(entry)}\n`);
    } catch {
      // Logging is optional.
    }
  }

  return {
    start(tool, detail) {
      const id = `${process.pid}-${++lastId}`;
      write({ id, event: "start", time: new Date().toISOString(), tool, detail });
      return id;
    },

    end(id, ok, message = "") {
      write({ id, event: "end", time: new Date().toISOString(), ok, message });
    },
  };
}
