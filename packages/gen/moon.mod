name = "unmbt/ciallo-gen"

version = "0.5.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "codegen", "openapi", "rpc", "ciallo" ]

description = "Compile-time code generator for unmbt/ciallo (#ciallo.schema, OpenAPI Eden SDK, #orm.*, wire DI, and migrate CLI)"

preferred_target = "wasm"

supported_targets = "-all+wasm+native"

import {
  "unmbt/ciallo-orm@0.4.0",
  "unmbt/ciallo-migrate@0.3.0",
  "moonbitlang/parser@0.4.9",
  "unmbt/cac@0.1.1",
}
