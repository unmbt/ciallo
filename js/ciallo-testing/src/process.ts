import { spawn, spawnSync, type ChildProcess } from "node:child_process";
import { rm } from "node:fs/promises";
import { createServer } from "node:net";

export interface RemoveWithRetryOptions {
  retries?: number;
  delayMs?: number;
}

export interface SpawnedServerOptions {
  /** Executable command to spawn. */
  cmd: string;
  /** Arguments passed to `cmd`. */
  args?: string[];
  /** Working directory for the spawned process. */
  cwd?: string;
  /** Extra or overridden environment variables. */
  env?: Record<string, string | undefined>;
  /** Full base URL (e.g. `"http://127.0.0.1:8080"`). If omitted, built from `host` and `port`. */
  baseUrl?: string;
  /** Hostname used when `baseUrl` is omitted (default: `"127.0.0.1"`). */
  host?: string;
  /** Port used when `baseUrl` is omitted. */
  port?: number;
  /** Health probe path appended to `baseUrl` (default: `"/healthz"`). */
  healthPath?: string;
  /** Predicate deciding whether a health probe response indicates readiness (default: `resp.ok`). */
  isHealthy?: (resp: Response) => boolean | Promise<boolean>;
  /** Startup readiness timeout in milliseconds (default: `15000`). */
  timeoutMs?: number;
  /** Delay between health probe attempts in milliseconds (default: `100`). */
  pollIntervalMs?: number;
  /** Grace period after SIGTERM before force-killing in milliseconds (default: `3000`). */
  shutdownTimeoutMs?: number;
  /** Files or directories removed after process exit (with Windows EBUSY/EPERM retry). */
  cleanupPaths?: string[];
  /** Forward child stdio to parent instead of capturing logs (default: `false`). */
  inheritStdio?: boolean;
}

export interface SpawnedServerHandle {
  baseUrl: string;
  port?: number;
  child: ChildProcess;
  getStdout(): string;
  getStderr(): string;
}

const MAX_CAPTURED_CHARS = 32_768;
const RETRYABLE_RM_CODES = new Set(["EBUSY", "EPERM", "ENOTEMPTY", "EACCES"]);

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function appendTail(current: string, chunk: string): string {
  const combined = current + chunk;
  if (combined.length <= MAX_CAPTURED_CHARS) return combined;
  return combined.slice(combined.length - MAX_CAPTURED_CHARS);
}

function formatHostForUrl(host: string): string {
  if (host.includes(":") && !host.startsWith("[")) {
    return `[${host}]`;
  }
  return host;
}

/**
 * Picks an ephemeral free TCP port on `host` (default `"127.0.0.1"`).
 */
export function pickFreePort(host = "127.0.0.1"): Promise<number> {
  return new Promise((resolve, reject) => {
    const server = createServer();
    server.unref();
    server.once("error", reject);
    server.listen(0, host, () => {
      const addr = server.address();
      if (!addr || typeof addr === "string") {
        server.close(() => reject(new Error("Failed to determine ephemeral port")));
        return;
      }
      const { port } = addr;
      server.close((err) => {
        if (err) reject(err);
        else resolve(port);
      });
    });
  });
}

/**
 * Removes a file or directory recursively with exponential backoff retries for
 * Windows delayed file-handle release (`EBUSY` / `EPERM` / `ENOTEMPTY` / `EACCES`).
 */
export async function removeWithRetry(
  targetPath: string,
  options: RemoveWithRetryOptions = {},
): Promise<void> {
  const retries = options.retries ?? 8;
  const baseDelayMs = options.delayMs ?? 50;

  for (let attempt = 0; attempt <= retries; attempt++) {
    try {
      await rm(targetPath, { recursive: true, force: true });
      return;
    } catch (err) {
      const code = (err as NodeJS.ErrnoException | undefined)?.code;
      if (attempt === retries || !code || !RETRYABLE_RM_CODES.has(code)) {
        throw err;
      }
      await sleep(baseDelayMs * (attempt + 1));
    }
  }
}

async function stopChildProcess(child: ChildProcess, shutdownTimeoutMs: number): Promise<void> {
  if (!child.pid || child.exitCode !== null || child.signalCode !== null) return;

  const waitForExit = (timeoutMs: number): Promise<boolean> =>
    new Promise((resolve) => {
      if (child.exitCode !== null || child.signalCode !== null) {
        resolve(true);
        return;
      }
      const timer = setTimeout(() => {
        child.off("exit", onExit);
        child.off("close", onExit);
        resolve(false);
      }, timeoutMs);
      const onExit = () => {
        clearTimeout(timer);
        child.off("exit", onExit);
        child.off("close", onExit);
        resolve(true);
      };
      child.once("exit", onExit);
      child.once("close", onExit);
    });

  if (process.platform === "win32") {
    // Kill the entire process tree on Windows BEFORE terminating the parent so
    // grandchildren (e.g. spawned via pnpm/bun/moon wrappers) never leak ports or file locks.
    spawnSync("taskkill", ["/PID", String(child.pid), "/T", "/F"], {
      stdio: "ignore",
      windowsHide: true,
    });
    const exited = await waitForExit(shutdownTimeoutMs);
    if (!exited) {
      try {
        child.kill("SIGKILL");
      } catch {
        // Ignore already-dead process
      }
      await waitForExit(2000);
    }
    return;
  }

  try {
    child.kill("SIGTERM");
  } catch {
    // Process may already have exited
  }

  const exitedGracefully = await waitForExit(shutdownTimeoutMs);
  if (exitedGracefully) return;

  try {
    child.kill("SIGKILL");
  } catch {
    // Ignore already-dead process
  }

  await waitForExit(2000);
}

/**
 * Spawns a server process, waits until its health endpoint responds, executes `fn`,
 * and guarantees process shutdown and Windows-safe file cleanup in `finally`.
 */
export async function withSpawnedServer<T>(
  options: SpawnedServerOptions,
  fn: (handle: SpawnedServerHandle) => Promise<T>,
): Promise<T> {
  const host = options.host ?? "127.0.0.1";
  let baseUrl: string;
  let port = options.port;
  if (options.baseUrl) {
    baseUrl = options.baseUrl.replace(/\/+$/, "");
    if (port === undefined) {
      const parsedPort = Number.parseInt(new URL(baseUrl).port, 10);
      if (Number.isFinite(parsedPort)) port = parsedPort;
    }
  } else if (port !== undefined) {
    baseUrl = `http://${formatHostForUrl(host)}:${port}`;
  } else {
    throw new Error("withSpawnedServer requires either `baseUrl` or `port`");
  }

  const healthPath = options.healthPath ?? "/healthz";
  const normalizedHealth = healthPath.startsWith("/") ? healthPath : `/${healthPath}`;
  const healthUrl = `${baseUrl}${normalizedHealth}`;
  const timeoutMs = options.timeoutMs ?? 15_000;
  const pollIntervalMs = options.pollIntervalMs ?? 100;
  const shutdownTimeoutMs = options.shutdownTimeoutMs ?? 3000;
  const isHealthy = options.isHealthy ?? ((resp: Response) => resp.ok);

  const mergedEnv: NodeJS.ProcessEnv = { ...process.env };
  if (options.env) {
    for (const [k, v] of Object.entries(options.env)) {
      if (v === undefined) delete mergedEnv[k];
      else mergedEnv[k] = v;
    }
  }

  let stdout = "";
  let stderr = "";
  let spawnErr: Error | null = null;
  let exitedEarly: { code: number | null; signal: NodeJS.Signals | null } | null = null;

  const child = spawn(options.cmd, options.args ?? [], {
    cwd: options.cwd,
    env: mergedEnv,
    stdio: options.inheritStdio ? "inherit" : ["ignore", "pipe", "pipe"],
    windowsHide: true,
  });

  if (!options.inheritStdio) {
    child.stdout?.on("data", (chunk: Buffer) => {
      stdout = appendTail(stdout, chunk.toString("utf8"));
    });
    child.stderr?.on("data", (chunk: Buffer) => {
      stderr = appendTail(stderr, chunk.toString("utf8"));
    });
  }

  child.once("error", (err) => {
    spawnErr = err;
  });
  child.once("exit", (code, signal) => {
    exitedEarly = { code, signal };
  });

  const formatLogs = (): string => {
    const parts: string[] = [];
    if (stdout.trim()) parts.push(`stdout:\n${stdout.trim()}`);
    if (stderr.trim()) parts.push(`stderr:\n${stderr.trim()}`);
    return parts.length > 0 ? `\n${parts.join("\n")}` : "";
  };

  let hasPrimaryError = false;
  try {
    const deadline = Date.now() + timeoutMs;
    let lastProbeErr = "";
    let ready = false;

    while (Date.now() < deadline) {
      if (spawnErr) {
        throw new Error(
          `Failed to spawn server '${options.cmd}': ${(spawnErr as Error).message}${formatLogs()}`,
        );
      }
      if (exitedEarly) {
        const info = exitedEarly as { code: number | null; signal: NodeJS.Signals | null };
        throw new Error(
          `Server '${options.cmd}' exited before becoming healthy (code=${info.code}, signal=${info.signal})${formatLogs()}`,
        );
      }

      try {
        const resp = await fetch(healthUrl, {
          signal: AbortSignal.timeout(Math.min(2000, Math.max(200, deadline - Date.now()))),
        });
        let ok = false;
        try {
          ok = await isHealthy(resp);
        } finally {
          await resp.body?.cancel().catch(() => {});
        }
        if (ok) {
          ready = true;
          break;
        }
        lastProbeErr = `HTTP ${resp.status}`;
      } catch (err) {
        lastProbeErr = err instanceof Error ? err.message : String(err);
      }

      await sleep(pollIntervalMs);
    }

    if (!ready) {
      throw new Error(
        `Timed out after ${timeoutMs}ms waiting for ${healthUrl} (last error: ${lastProbeErr})${formatLogs()}`,
      );
    }

    // Invoke user callback strictly outside the readiness retry loop so callback
    // exceptions propagate immediately without being swallowed or retried.
    return await fn({
      baseUrl,
      port,
      child,
      getStdout: () => stdout,
      getStderr: () => stderr,
    });
  } catch (err) {
    hasPrimaryError = true;
    throw err;
  } finally {
    await stopChildProcess(child, shutdownTimeoutMs);
    if (options.cleanupPaths && options.cleanupPaths.length > 0) {
      let firstCleanupErr: unknown;
      let hasCleanupErr = false;
      for (const p of options.cleanupPaths) {
        try {
          await removeWithRetry(p);
        } catch (err) {
          if (!hasCleanupErr) {
            firstCleanupErr = err;
            hasCleanupErr = true;
          }
        }
      }
      if (hasCleanupErr && !hasPrimaryError) {
        throw firstCleanupErr;
      }
    }
  }
}
