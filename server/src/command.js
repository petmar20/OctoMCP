import { spawn } from "node:child_process";

const MAX_OUTPUT_CHARS = 50000;

const SHELLS = {
  powershell: (command) => ["powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", command]],
  cmd: (command) => ["cmd.exe", ["/d", "/s", "/c", command]],
};

function truncate(text) {
  if (text.length <= MAX_OUTPUT_CHARS) return text;
  return `${text.slice(0, MAX_OUTPUT_CHARS)}\n[output cut at ${MAX_OUTPUT_CHARS} characters]`;
}

/**
 * Runs a command on this machine and collects its output.
 */
export function runCommand(command, shell, timeoutSeconds) {
  const [program, args] = SHELLS[shell](command);

  return new Promise((resolve) => {
    // stdin is ignored so the command can't read the MCP stream.
    const child = spawn(program, args, { windowsHide: true, stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    let timedOut = false;

    const timer = setTimeout(() => {
      timedOut = true;
      child.kill();
    }, timeoutSeconds * 1000);

    child.stdout.on("data", (chunk) => (stdout += chunk));
    child.stderr.on("data", (chunk) => (stderr += chunk));

    child.on("error", (error) => {
      clearTimeout(timer);
      resolve({ exitCode: null, stdout: "", stderr: error.message, timedOut: false });
    });

    child.on("close", (exitCode) => {
      clearTimeout(timer);
      resolve({ exitCode, stdout: truncate(stdout), stderr: truncate(stderr), timedOut });
    });
  });
}
