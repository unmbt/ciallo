name = "unmbt/ciallo-example-fullstack-ssr"

version = "0.1.0"

private = true

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/webstd@0.2.0",
  "unmbt/ciallo@0.3.0",
  "unmbt/ciallo-compress@0.3.0",
  "unmbt/ciallo-static@0.3.0",
  "unmbt/ciallo-ssr@0.3.0",
  "unmbt/ciallo-ssr-qjs@0.3.0",
  "unmbt/ciallo-native@0.3.0",
  "unmbt/ciallo-js@0.3.0",
  "unmbt/ciallo-testing@0.3.0",
}

rule(
  name: "ciallo_schema",
  command: "moonrun ../../_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm schema $input -o $output",
)
