name = "unmbt/ciallo-driver-sqlite"

version = "0.1.1"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "sqlite", "sqlite3", "wal", "orm", "driver", "ciallo" ]

description = "Production SQLite driver (Native vendored sqlite3 WAL C FFI + Node node:sqlite / Bun bun:sqlite, 1-Writer + N-Readers pool) for unmbt/ciallo-orm"

preferred_target = "native"

supported_targets = "-all+native+js"

import {
  "unmbt/ciallo-data@0.1.1",
  "unmbt/ciallo-orm@0.1.1",
}
