name = "unmbt/ciallo-blob"

version = "0.1.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "blob", "storage", "r2", "fs", "s3", "ciallo" ]

description = "Cross-target writable blob/attachment storage abstraction (BlobStore, MemoryBlobStore, FsBlobStore, Cloudflare R2BlobStore, BlobBundle) for unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/webstd@0.4.0",
  "unmbt/ciallo@0.5.0",
  "unmbt/ciallo-config@0.4.0",
}
