name = "unmbt/ciallo-driver-pg"

version = "0.3.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [
  "postgres",
  "postgresql",
  "pg",
  "orm",
  "driver",
  "scram",
  "ciallo",
]

description = "PostgreSQL v3 wire driver (SCRAM-SHA-256, LRU prepared statement cache, cancellation propagation, TLS, and JS Serverless bridge) for unmbt/ciallo-orm"

preferred_target = "native"

supported_targets = "-all+native+js+wasm+wasm-gc"

import {
  "unmbt/webstd@0.3.0",
  "unmbt/ciallo-data@0.3.0",
  "unmbt/ciallo-orm@0.3.0",
}
