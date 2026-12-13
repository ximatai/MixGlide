#!/bin/zsh
# Reviewed Sparkle 2.10.1 binary from the locked SwiftPM distribution.
set -euo pipefail
tool="$1/generate_appcast"
expected=cdc53c1da293c5f89648929678df2072f72a9f18d91744a06fcb8cc0e12a3219
[[ -x "$tool" && ! -L "$tool" && "$(shasum -a 256 < "$tool" | awk '{print $1}')" == "$expected" ]] ||
  { print -u2 'Unexpected Sparkle signing tool'; exit 1; }
