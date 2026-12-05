name = "unmbt/ciallo-example-fullstack-rabbita"

version = "0.1.0"

private = true

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/webstd@0.2.0",
  "unmbt/ciallo@0.3.0",
  "unmbt/ciallo-compress@0.3.0",
  "unmbt/ciallo-static@0.3.0",
  "unmbt/ciallo-ssr@0.3.0",
  "unmbt/ciallo-ssr-rabbita@0.3.0",
  "unmbt/ciallo-native@0.3.0",
  "unmbt/ciallo-js@0.3.0",
  "unmbt/ciallo-wasi@0.3.0",
  "moonbit-community/rabbita@0.18.0",
}

rule(
  name: "ciallo_schema",
  command: "moonrun ../../_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm schema $input -o $output",
)
