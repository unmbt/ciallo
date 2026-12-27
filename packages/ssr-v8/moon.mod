name = "unmbt/ciallo-ssr-v8"

version = "0.5.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [
  "ssr",
  "v8",
  "wintertc",
  "typescript",
  "fullstack",
  "streaming",
  "ciallo",
]

description = "Native V8 WinterTC SSR engine (exclusive V8Worker lease pool, WinterTC Heap Snapshot & ESM Module Code Cache, native TypeScript & embedded ICU Intl, virtual node:async_hooks AsyncLocalStorage, concurrent TaskGroup fetch pump, streaming Body::stream_with_cleanup, dual-layer CPU/wall timeouts) for unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native"

import {
  "unmbt/webstd@0.5.0",
  "unmbt/ciallo@0.5.0",
  "unmbt/ciallo-data@0.5.0",
  "unmbt/ciallo-static@0.5.0",
  "unmbt/ciallo-ssr@0.5.0",
  "unmbt/ciallo-ssr-wintertc@0.5.0",
  "unmbt/v8@0.1.0",
}
