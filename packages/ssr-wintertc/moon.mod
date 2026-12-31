name = "unmbt/ciallo-ssr-wintertc"

version = "0.6.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "ssr", "wintertc", "web-apis", "fullstack", "streaming", "ciallo" ]

description = "Engine-neutral WinterTC bootstrap (two-phase V8 Snapshot / QuickJS bytecode compatible), OS CSPRNG entropy, WHATWG URL utilities, and concurrent sub-fetch HTTP bridge shared by native SSR engines in unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native"

import {
  "unmbt/webstd@0.5.0",
  "unmbt/ciallo@0.6.0",
  "unmbt/ciallo-ssr@0.5.0",
}
