import type { ChildProcess, StdioOptions } from "node:child_process";
import { spawn, spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { join } from "node:path";

export interface CommandSpec {
  command: string;
  args: string[];
  cwd: string;
  env?: NodeJS.ProcessEnv;
  silent?: boolean;
}

export type RunnerFn = (spec: CommandSpec) => void;

export interface ResolvedCommand {
  command: string;
  useCmdShim: boolean;
}

const WIN_CMD_SHIMS = new Set(["pnpm", "npm", "npx", "corepack"]);

function stripOuterQuotes(s: string): string {
  const trimmed = s.trim();
  if (trimmed.length >= 2 && trimmed.startsWith("\"") && trimmed.endsWith("\"")) {
    return trimmed.slice(1, -1);
  }
  return trimmed;
}

/**
 * Resolves a command for cross-platform `spawnSync`:
 * - On POSIX: always runs directly without a shell.
 * - On Windows: walks `PATH` directory-by-directory in order (stripping quoted entries)
 *   checking `.exe`, `.com`, `.cmd`, `.bat` in precedence order so shims earlier in `PATH`
 *   are never shadowed by `.exe` binaries later in `PATH`.
 */
export function resolvePlatformCommand(
  command: string,
  platform: NodeJS.Platform = process.platform,
  envPath: string | undefined = process.env["PATH"] ?? process.env["Path"],
): ResolvedCommand {
  if (platform !== "win32") {
    return { command, useCmdShim: false };
  }
  const lower = command.toLowerCase();
  if (lower.endsWith(".cmd") || lower.endsWith(".bat")) {
    return { command, useCmdShim: true };
  }
  if (lower.endsWith(".exe") || lower.endsWith(".com")) {
    return { command, useCmdShim: false };
  }
  if (command.includes("/") || command.includes("\\")) {
    return { command, useCmdShim: false };
  }
  if (envPath) {
    const dirs = envPath
      .split(";")
      .map(stripOuterQuotes)
      .filter((d) => d.length > 0);
    for (const dir of dirs) {
      for (const ext of [".exe", ".com"]) {
        const binCandidate = join(dir, `${command}${ext}`);
        if (existsSync(binCandidate)) {
          return { command: binCandidate, useCmdShim: false };
        }
      }
      for (const ext of [".cmd", ".bat"]) {
        const shimCandidate = join(dir, `${command}${ext}`);
        if (existsSync(shimCandidate)) {
          return { command: shimCandidate, useCmdShim: true };
        }
      }
    }
  }
  return { command, useCmdShim: WIN_CMD_SHIMS.has(lower) };
}

/**
 * Quotes a single token for Windows `cmd.exe /d /s /c "..."` execution without
 * triggering Node.js DEP0190 or breaking paths/arguments containing spaces or metacharacters.
 */
export function quoteWindowsCmdToken(token: string): string {
  if (/[\r\n\0]/.test(token)) {
    throw new Error("Command arguments must not contain CR, LF, or NUL characters");
  }
  if (token.length === 0) {
    return "\"\"";
  }
  // Escape embedded double quotes; quote tokens with whitespace or cmd.exe metacharacters
  const escaped = token.replace(/"/g, "\"\"");
  if (/[\s"&|<>^()!;=,%]/.test(token)) {
    return `"${escaped}"`;
  }
  return escaped;
}

export function buildWindowsCmdLine(
  command: string,
  args: readonly string[],
): string {
  const parts = [quoteWindowsCmdToken(command), ...args.map(quoteWindowsCmdToken)];
  return parts.join(" ");
}

export function formatCommand(command: string, args: readonly string[]): string {
  const parts = [command, ...args].map((part) =>
    /[\s"']/.test(part) ? JSON.stringify(part) : part,
  );
  return parts.join(" ");
}

export function runCommand(spec: CommandSpec): void {
  const pretty = formatCommand(spec.command, spec.args);
  if (!spec.silent) {
    console.log(`==> ${pretty}`);
  }
  const mergedEnv: NodeJS.ProcessEnv = spec.env
    ? { ...process.env, ...spec.env }
    : process.env;
  const effectivePath = mergedEnv["PATH"] ?? mergedEnv["Path"];
  const resolved = resolvePlatformCommand(
    spec.command,
    process.platform,
    effectivePath,
  );

  const res = resolved.useCmdShim
    ? spawnSync(
        mergedEnv["ComSpec"] ?? "cmd.exe",
        ["/d", "/s", "/c", `"${buildWindowsCmdLine(resolved.command, spec.args)}"`],
        {
          cwd: spec.cwd,
          stdio: "inherit",
          shell: false,
          windowsVerbatimArguments: true,
          env: mergedEnv,
        },
      )
    : spawnSync(resolved.command, spec.args, {
        cwd: spec.cwd,
        stdio: "inherit",
        shell: false,
        env: mergedEnv,
      });

  if (res.error) {
    throw new Error(`Failed to spawn command (${pretty}): ${res.error.message}`);
  }
  if (res.status !== 0) {
    throw new Error(`Command failed (exit ${res.status ?? "signal"}): ${pretty}`);
  }
}

export interface CaptureResult {
  status: number | null;
  stdout: string;
  stderr: string;
  error?: Error;
}

export function runCommandCapture(
  spec: CommandSpec,
  platform: NodeJS.Platform = process.platform,
): CaptureResult {
  const mergedEnv: NodeJS.ProcessEnv = spec.env
    ? { ...process.env, ...spec.env }
    : process.env;
  const effectivePath = mergedEnv["PATH"] ?? mergedEnv["Path"];
  const resolved = resolvePlatformCommand(spec.command, platform, effectivePath);

  const res = resolved.useCmdShim
    ? spawnSync(
        mergedEnv["ComSpec"] ?? "cmd.exe",
        ["/d", "/s", "/c", `"${buildWindowsCmdLine(resolved.command, spec.args)}"`],
        {
          cwd: spec.cwd,
          stdio: "pipe",
          encoding: "utf8",
          shell: false,
          windowsVerbatimArguments: true,
          env: mergedEnv,
        },
      )
    : spawnSync(resolved.command, spec.args, {
        cwd: spec.cwd,
        stdio: "pipe",
        encoding: "utf8",
        shell: false,
        env: mergedEnv,
      });

  return {
    status: res.status,
    stdout: typeof res.stdout === "string" ? res.stdout : "",
    stderr: typeof res.stderr === "string" ? res.stderr : "",
    ...(res.error ? { error: res.error } : {}),
  };
}

export interface ManagedCommandSpec extends CommandSpec {
  stdio?: StdioOptions;
  detached?: boolean;
  platform?: NodeJS.Platform;
}

export interface ProcessExit {
  code: number | null;
  signal: NodeJS.Signals | null;
  error?: Error;
}

export interface ManagedProcess {
  readonly child: ChildProcess;
  readonly pid: number | undefined;
  readonly exited: Promise<ProcessExit>;
  stop(drainTimeoutMs?: number): Promise<ProcessExit>;
}

/**
 * Spawns an asynchronous managed child process with cross-platform process-tree
 * termination and guaranteed `close` awaiting in `stop()` so listening sockets
 * are released before a replacement server starts.
 */
export function spawnManaged(spec: ManagedCommandSpec): ManagedProcess {
  const platform = spec.platform ?? process.platform;
  const mergedEnv: NodeJS.ProcessEnv = spec.env
    ? { ...process.env, ...spec.env }
    : process.env;
  const effectivePath = mergedEnv["PATH"] ?? mergedEnv["Path"];
  const resolved = resolvePlatformCommand(spec.command, platform, effectivePath);
  const stdio: StdioOptions = spec.stdio ?? "inherit";
  const isPosixDetached = platform !== "win32" && spec.detached !== false;

  const child = resolved.useCmdShim
    ? spawn(
        mergedEnv["ComSpec"] ?? "cmd.exe",
        ["/d", "/s", "/c", `"${buildWindowsCmdLine(resolved.command, spec.args)}"`],
        {
          cwd: spec.cwd,
          stdio,
          shell: false,
          windowsVerbatimArguments: true,
          env: mergedEnv,
          detached: false,
        },
      )
    : spawn(resolved.command, spec.args, {
        cwd: spec.cwd,
        stdio,
        shell: false,
        env: mergedEnv,
        detached: isPosixDetached,
      });

  let settled = false;
  let resolveExit!: (exit: ProcessExit) => void;
  const exited = new Promise<ProcessExit>((resolve) => {
    resolveExit = resolve;
  });

  const finish = (exit: ProcessExit): void => {
    if (settled) return;
    settled = true;
    resolveExit(exit);
  };

  child.once("close", (code, signal) => {
    finish({ code, signal });
  });
  child.once("error", (error) => {
    finish({ code: null, signal: null, error });
  });

  let stopPromise: Promise<ProcessExit> | null = null;
  const stop = (drainTimeoutMs = 3000): Promise<ProcessExit> => {
    if (settled) return exited;
    if (stopPromise) return stopPromise;
    stopPromise = (async () => {
      const pid = child.pid;
      if (pid === undefined) {
        return exited;
      }
      const sendPosix = (sig: NodeJS.Signals): void => {
        try {
          if (isPosixDetached) {
            process.kill(-pid, sig);
          } else {
            child.kill(sig);
          }
        } catch {
          // Process may have already exited.
        }
      };
      const killWindowsTree = (): void => {
        try {
          spawnSync("taskkill", ["/PID", String(pid), "/T", "/F"], {
            stdio: "ignore",
            windowsHide: true,
          });
        } catch {
          // Best-effort cleanup.
        }
      };

      if (platform === "win32") {
        if (resolved.useCmdShim) {
          killWindowsTree();
        } else {
          try {
            child.kill("SIGTERM");
          } catch {
            killWindowsTree();
          }
        }
      } else {
        sendPosix("SIGTERM");
      }

      const timeout = Math.max(0, drainTimeoutMs);
      let timer: ReturnType<typeof setTimeout> | undefined;
      if (!settled && timeout > 0) {
        timer = setTimeout(() => {
          if (settled) return;
          if (platform === "win32") {
            killWindowsTree();
          } else {
            sendPosix("SIGKILL");
          }
        }, timeout);
        timer.unref?.();
      } else if (!settled && timeout === 0) {
        if (platform === "win32") {
          killWindowsTree();
        } else {
          sendPosix("SIGKILL");
        }
      }

      try {
        return await exited;
      } finally {
        if (timer !== undefined) clearTimeout(timer);
      }
    })();
    return stopPromise;
  };

  return {
    child,
    get pid() {
      return child.pid;
    },
    exited,
    stop,
  };
}
