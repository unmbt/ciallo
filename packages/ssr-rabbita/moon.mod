name = "unmbt/ciallo-ssr-rabbita"

version = "0.3.0"

readme = "README.mbt.md"

repository = "https://github.com/unmbt/ciallo"

license = "MIT"

keywords = [ "ssr", "rabbita", "fullstack", "html", "hydration", "ciallo" ]

description = "Pure MoonBit cross-target (native/js/wasm) SSR engine for moonbit-community/rabbita (zero QuickJS, typed async loaders, HTML-safe JSON hydration, Warren HMR, and Transcript hydration) on unmbt/ciallo"

preferred_target = "native"

supported_targets = "-all+native+js+wasm"

import {
  "unmbt/webstd@0.2.0",
  "unmbt/ciallo@0.3.0",
  "unmbt/ciallo-ssr@0.3.0",
  "moonbit-community/rabbita@0.18.0",
}
