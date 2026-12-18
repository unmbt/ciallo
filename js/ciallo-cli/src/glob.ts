import { readdirSync } from "node:fs";
import { join } from "node:path";

export function normalizeSlashes(p: string): string {
  return p.replace(/\\/g, "/");
}

export function isDefaultIgnoredDirName(name: string): boolean {
  return (
    name === ".git" ||
    name === ".mooncakes" ||
    name === "node_modules" ||
    name === "dist" ||
    name.startsWith("_build") ||
    name.startsWith("target")
  );
}

/**
 * Compiles a minimal POSIX-style glob (`*`, `**`, `?`) into a RegExp matching
 * forward-slash normalized paths from start to end.
 */
export function globToRegExp(pattern: string): RegExp {
  const norm = normalizeSlashes(pattern).replace(/^\.\//, "");
  let out = "^";
  for (let i = 0; i < norm.length; i++) {
    const ch = norm[i]!;
    if (ch === "*") {
      if (norm[i + 1] === "*") {
        if (norm[i + 2] === "/") {
          out += "(?:.*/)?";
          i += 2;
        } else {
          out += ".*";
          i += 1;
        }
      } else {
        out += "[^/]*";
      }
    } else if (ch === "?") {
      out += "[^/]";
    } else if (/[.+^${}()|[\]\\]/.test(ch)) {
      out += `\\${ch}`;
    } else {
      out += ch;
    }
  }
  out += "$";
  return new RegExp(out);
}

/**
 * Splits a glob pattern into its static directory prefix (before any wildcard)
 * and the remaining pattern relative to that prefix.
 */
export function splitGlobPrefix(pattern: string): { base: string; rest: string } {
  const norm = normalizeSlashes(pattern).replace(/^\.\//, "");
  const parts = norm.split("/");
  const baseParts: string[] = [];
  let idx = 0;
  for (; idx < parts.length; idx++) {
    const part = parts[idx]!;
    if (/[*?[\]{}]/.test(part)) break;
    baseParts.push(part);
  }
  if (idx === parts.length) {
    // No wildcard at all: treat parent dir as base and last segment as rest
    const file = baseParts.pop() ?? "";
    return { base: baseParts.join("/") || ".", rest: file };
  }
  return {
    base: baseParts.join("/") || ".",
    rest: parts.slice(idx).join("/"),
  };
}

/**
 * Recursively walks `rootDir` returning relative POSIX-normalized file paths,
 * skipping default build/cache/dependency directories.
 */
export function walkFilesSync(
  rootDir: string,
  relPrefix = "",
  out: string[] = [],
): string[] {
  let entries;
  try {
    entries = readdirSync(rootDir, { withFileTypes: true });
  } catch {
    return out;
  }
  entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  for (const entry of entries) {
    const rel = relPrefix ? `${relPrefix}/${entry.name}` : entry.name;
    if (entry.isDirectory()) {
      if (isDefaultIgnoredDirName(entry.name)) continue;
      walkFilesSync(join(rootDir, entry.name), rel, out);
    } else if (entry.isFile()) {
      out.push(rel);
    }
  }
  return out;
}
