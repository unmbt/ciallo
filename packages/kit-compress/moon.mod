name = "unmbt/ciallo-compress"

version = "0.3.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "compress", "gzip", "deflate", "http", "streaming", "ciallo" ]

description = "Streaming HTTP response compression (gzip/deflate, Accept-Encoding q-weight negotiation, deduplicated Vary, BREACH protection) for unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native+js+wasm+wasm-gc"

import {
  "unmbt/webstd@0.2.0",
  "unmbt/ciallo@0.3.0",
}
