name = "unmbt/ciallo-migrate"

version = "0.5.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "migrate", "sql", "schema", "sha256", "ciallo" ]

description = "Schema diff, SHA-256 drift detection, transactional migrations, and idempotent seeds for unmbt/ciallo-orm"

preferred_target = "native"

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/webstd@0.5.0",
  "unmbt/ciallo-data@0.5.0",
  "unmbt/ciallo-orm@0.5.0",
  "unmbt/ciallo-driver-pg@0.5.0",
  "unmbt/ciallo-driver-mysql@0.5.0",
  "unmbt/ciallo-driver-sqlite@0.5.0",
  "unmbt/cac@0.1.2",
}
