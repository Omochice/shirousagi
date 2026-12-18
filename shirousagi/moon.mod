name = "omochice/shirousagi"

// x-release-please-start-version

version = "0.1.0"
// x-release-please-end

license = "Zlib"

import {
  "Omochice/getpass@0.1.1",
  "Omochice/keyring@0.6.0",
  "Omochice/mcp@0.6.0",
  "Omochice/schema@0.6.0",
  "moonbitlang/async@0.22.11",
  // x-release-please-start-version
  "omochice/trac@0.1.0",
  // x-release-please-end
}

preferred_target = "native"

source = "src"

warnings = "+unused_optional_argument+unused_default_value"
