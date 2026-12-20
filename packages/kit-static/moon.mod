name = "unmbt/ciallo-static"

version = "0.5.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "static", "vfs", "etag", "range", "http", "ciallo" ]

description = "Static asset serving and embedded virtual filesystem (RFC 9110 ETag/304, Range/If-Range 206, precompressed .br/.gz, path traversal guard) for unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native+js+wasm+wasm-gc"

import {
  "unmbt/webstd@0.5.0",
  "unmbt/ciallo@0.5.0",
  "unmbt/ciallo-js@0.5.0",
}
