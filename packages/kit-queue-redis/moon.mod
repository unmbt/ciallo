name = "unmbt/ciallo-queue-redis"

version = "0.4.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "queue", "redis", "job-queue", "ciallo" ]

description = "Production Redis-backed JobQueue implementation (UUIDv7, atomic Lua leasing, delayed ZSET, DLQ) for unmbt/ciallo-queue"

preferred_target = "native"

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/ciallo@0.4.0",
  "unmbt/ciallo-id@0.4.0",
  "unmbt/ciallo-queue@0.4.0",
  "unmbt/ciallo-data@0.3.0",
  "unmbt/ciallo-redis@0.3.0",
}
