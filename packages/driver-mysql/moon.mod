name = "unmbt/ciallo-driver-mysql"

version = "0.5.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "mysql", "mariadb", "orm", "driver", "sql", "ciallo" ]

description = "MySQL 5.7/8.0 wire protocol driver (mysql_native_password, caching_sha2_password, LRU prepared statement cache, TLS, Node/Bun native TCP, and mysql2 JS bridge) for unmbt/ciallo-orm"

preferred_target = "native"

supported_targets = "-all+native+js+wasm+wasm-gc"

import {
  "unmbt/webstd@0.5.0",
  "unmbt/ciallo-data@0.5.0",
  "unmbt/ciallo-orm@0.5.0",
}
