#!/usr/bin/env bun
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { resolve } from "node:path";

const DEMO_DIR = resolve(import.meta.dir, "..");
const ROOT = resolve(DEMO_DIR, "../..");
const IS_WIN = process.platform === "win32";

export function run(cmd, args, cwd = ROOT, capture = false) {
  const pretty = `${cmd} ${args.join(" ")}`;
  console.log(`\n==> [${cwd.replace(ROOT, ".") || "."}] ${pretty}`);
  const res = spawnSync(cmd, args, {
    cwd,
    stdio: capture ? ["inherit", "pipe", "inherit"] : "inherit",
    encoding: "utf8",
    shell: IS_WIN && (cmd === "moon" || cmd === "moonrun" || cmd === "bun"),
  });
  if (res.error) throw res.error;
  if (res.status !== 0) {
    throw new Error(`Command failed (${res.status}): ${pretty}`);
  }
  return res.stdout ?? "";
}

export function resolvePackBin() {
  const exe = resolve(
    ROOT,
    "_build/native/release/build/unmbt/ciallo-ssr-qjs/cmd/ciallo-qjs-pack/ciallo-qjs-pack.exe",
  );
  if (existsSync(exe)) return exe;
  const bin = resolve(
    ROOT,
    "_build/native/release/build/unmbt/ciallo-ssr-qjs/cmd/ciallo-qjs-pack/ciallo-qjs-pack",
  );
  if (existsSync(bin)) return bin;
  throw new Error("ciallo-qjs-pack binary not found");
}

export function buildAndPackVinext({ checkIdempotency = false } = {}) {
  run("moon", ["build", "packages/ssr-qjs/cmd/ciallo-qjs-pack", "--target", "native", "--release"]);
  run("bun", ["run", "build:frontend"], DEMO_DIR);

  const packBin = resolvePackBin();
  const nativeDir = resolve(DEMO_DIR, "cmd/server-native");
  const esmArgs = [
    "--dir",
    resolve(DEMO_DIR, "dist/server"),
    "--entry",
    "/index.js",
    "--out",
    resolve(nativeDir, "qjs_bundle.gen.mbt"),
    "--c-out",
    resolve(nativeDir, "qjs_bundle.gen.c"),
    "--c-prefix",
    "ciallo_vinext",
  ];
  run(packBin, esmArgs);
  if (checkIdempotency) run(packBin, [...esmArgs, "--check"]);

  const assetArgs = [
    "--assets-only",
    "--dir",
    resolve(DEMO_DIR, "dist/client"),
    "--out",
    resolve(nativeDir, "assets.gen.mbt"),
  ];
  run(packBin, assetArgs);
  if (checkIdempotency) run(packBin, [...assetArgs, "--check"]);
}

if (import.meta.main) {
  buildAndPackVinext({ checkIdempotency: true });
}
