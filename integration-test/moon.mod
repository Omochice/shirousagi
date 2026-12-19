name = "omochice/integration-test"

// x-release-please-start-version

version = "0.2.0"
// x-release-please-end

license = "Zlib"

import {
  "Omochice/mcp@0.6.0",
  "moonbitlang/async@0.22.11",
  // x-release-please-start-version
  "omochice/shirousagi@0.2.0",
  "omochice/trac@0.2.0",
  // x-release-please-end
}

preferred_target = "native"

source = "src"

warnings = "+unused_optional_argument+unused_default_value"
