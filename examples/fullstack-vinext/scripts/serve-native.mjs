#!/usr/bin/env bun
import { resolve } from "node:path";
import { buildAndPackVinext, run } from "./build-and-pack.mjs";

const DEMO_DIR = resolve(import.meta.dir, "..");
const port = process.env.PORT || "8081";

buildAndPackVinext();
run(
  "moon",
  ["-C", DEMO_DIR, "run", "cmd/server-native", "--target", "native", "--release", "--", "--port", port],
);
