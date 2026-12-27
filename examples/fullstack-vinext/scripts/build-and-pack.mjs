#!/usr/bin/env bun
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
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
    shell:
      IS_WIN &&
      (cmd === "moon" ||
        cmd === "moonrun" ||
        cmd === "moonx" ||
        cmd === "bun" ||
        cmd === "pnpm"),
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

export function configureV8Consumer() {
  const targetPkgRel = "cmd/server-native/moon.pkg";
  const targetPkgAbs = resolve(DEMO_DIR, targetPkgRel);
  const originalMoonPkg = readFileSync(targetPkgAbs, "utf8");
  let restored = false;
  function restoreMoonPkg() {
    if (restored) return;
    restored = true;
    writeFileSync(targetPkgAbs, originalMoonPkg, "utf8");
  }

  try {
    const fetchScriptRel = ".mooncakes/unmbt/v8/scripts/fetch_v8.mbtx";
    const fetchScriptAbs = resolve(DEMO_DIR, fetchScriptRel);
    if (!existsSync(fetchScriptAbs)) {
      run("moon", ["update"], DEMO_DIR);
      run("moon", ["check", "--target", "native", "../../packages/ssr-v8"], DEMO_DIR);
    }
    run(
      "moonx",
      [fetchScriptRel, "--consumer", "--target-pkg", targetPkgRel],
      DEMO_DIR,
    );
  } catch (err) {
    restoreMoonPkg();
    throw err;
  }

  return restoreMoonPkg;
}

export function buildAndPackVinext({ checkIdempotency = false } = {}) {
  const pluginDist = resolve(ROOT, "js/vite-plugin-ciallo/dist/index.js");
  if (!existsSync(pluginDist)) {
    run(
      "pnpm",
      ["--dir", resolve(ROOT, "js"), "--filter", "@unmbt/vite-plugin-ciallo", "build"],
      ROOT,
    );
  }
  run("moon", [
    "build",
    "packages/ssr-qjs/cmd/ciallo-qjs-pack",
    "--target",
    "native",
    "--release",
  ]);
  run("bun", ["run", "build:frontend"], DEMO_DIR);

  const nativeDir = resolve(DEMO_DIR, "cmd/server-native");
  for (const legacy of ["qjs_bundle.gen.c", "qjs_bundle.gen.mbt"]) {
    const p = resolve(nativeDir, legacy);
    if (existsSync(p)) rmSync(p, { force: true });
  }

  const packBin = resolvePackBin();
  const assetsOut = resolve(nativeDir, "assets.gen.mbt");
  const packArgs = [
    "--assets-only",
    "--dir",
    resolve(DEMO_DIR, "dist/client"),
    "--out",
    assetsOut,
  ];
  run(packBin, packArgs);
  if (checkIdempotency) run(packBin, [...packArgs, "--check"]);
}

if (import.meta.main) {
  buildAndPackVinext({ checkIdempotency: true });
}
