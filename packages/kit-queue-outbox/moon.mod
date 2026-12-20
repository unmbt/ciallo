name = "unmbt/ciallo-queue-outbox"

version = "0.5.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "queue", "outbox", "orm", "transactional-outbox", "ciallo" ]

description = "ORM Transactional Outbox relay (atomic FOR UPDATE SKIP LOCKED / UPDATE RETURNING, backoff, DLQ) for unmbt/ciallo-queue"

preferred_target = "native"

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/ciallo@0.5.0",
  "unmbt/ciallo-id@0.5.0",
  "unmbt/ciallo-queue@0.5.0",
  "unmbt/ciallo-data@0.5.0",
  "unmbt/ciallo-orm@0.5.0",
}
