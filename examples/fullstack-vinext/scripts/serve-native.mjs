#!/usr/bin/env bun
import { resolve } from "node:path";
import { buildAndPackVinext, configureV8Consumer, run } from "./build-and-pack.mjs";

const DEMO_DIR = resolve(import.meta.dir, "..");
const port = process.env.PORT || "8081";

buildAndPackVinext();
const restoreMoonPkg = configureV8Consumer();
process.on("SIGINT", () => {
  restoreMoonPkg();
  process.exit(130);
});
process.on("SIGTERM", () => {
  restoreMoonPkg();
  process.exit(143);
});
try {
  run(
    "moon",
    [
      "run",
      "cmd/server-native",
      "--target",
      "native",
      "--release",
      "--",
      "--port",
      port,
      "--server-dir",
      resolve(DEMO_DIR, "dist/server"),
    ],
    DEMO_DIR,
  );
} finally {
  restoreMoonPkg();
}
