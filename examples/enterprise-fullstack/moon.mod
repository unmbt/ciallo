name = "unmbt/ciallo-example-enterprise"

version = "0.1.0"

private = true

supported_targets = "-all+native+js"

import {
  "unmbt/webstd@0.2.0",
  "unmbt/ciallo-id@0.3.0",
  "unmbt/ciallo@0.3.0",
  "unmbt/ciallo-data@0.2.0",
  "unmbt/ciallo-orm@0.2.0",
  "unmbt/ciallo-driver-sqlite@0.2.0",
  "unmbt/ciallo-config@0.3.0",
  "unmbt/ciallo-security@0.3.0",
  "unmbt/ciallo-resilience@0.3.0",
  "unmbt/ciallo-actuator@0.3.0",
  "unmbt/ciallo-otel@0.3.0",
  "unmbt/ciallo-mcp@0.3.0",
  "unmbt/ciallo-ssr@0.3.0",
  "unmbt/ciallo-testing@0.3.0",
}

rule(
  name: "ciallo_schema",
  command: "moonrun ../../_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm schema $input -o $output",
)
