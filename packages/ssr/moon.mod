name = "unmbt/ciallo-ssr"

version = "0.3.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "ssr", "swr", "fullstack", "http", "wintercg", "ciallo" ]

description = "Cross-target (native/js/wasm) SSR orchestration core (SsrBundle, SsrEngine, privacy-safe SWR + SingleFlight, in-process loopback fetch, DevProxyEngine, JsNativeModuleEngine) for unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/webstd@0.2.0",
  "unmbt/ciallo@0.3.0",
  "unmbt/ciallo-static@0.3.0",
  "unmbt/ciallo-data@0.2.0",
}
