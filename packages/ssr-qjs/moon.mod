name = "unmbt/ciallo-ssr-qjs"

version = "0.5.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "ssr", "quickjs", "wintertc", "fullstack", "streaming", "ciallo" ]

description = "Native QuickJS-NG WinterTC SSR engine (exclusive QjsWorker lease pool, host-accelerated Web APIs, single-lease AsyncLocalStorage, concurrent fetch microtask pump, streaming Body::stream_with_cleanup, dual-layer timeouts) for unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native"

import {
  "unmbt/webstd@0.5.0",
  "unmbt/ciallo@0.5.0",
  "unmbt/ciallo-data@0.5.0",
  "unmbt/ciallo-static@0.5.0",
  "unmbt/ciallo-compress@0.5.0",
  "unmbt/ciallo-ssr@0.5.0",
  "unmbt/ciallo-ssr-wintertc@0.5.0",
  "unmbt/quickjs@0.4.0",
  "unmbt/cac@0.1.2",
}
