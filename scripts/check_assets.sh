#!/usr/bin/env bash
set -euo pipefail

# Tailwind scans both the application and the locked SaladUI sources.
test -f deps/salad_ui/lib/salad_ui/button.ex
npm ci --prefix assets/workplace --no-audit --no-fund

check() {
  npm --prefix assets/workplace run "$1"
  if ! git ls-files --error-unmatch "$2" >/dev/null || ! git diff --quiet HEAD -- "$2"; then
    echo "Stale $2. Run npm --prefix assets/workplace run $1 and commit the result." >&2
    exit 1
  fi
}

check build priv/static/workplace/salad-utilities.css
check build:description priv/static/vendor/staff-description.js
check build:calendar priv/static/vendor/cally.js
check build:cropper priv/static/vendor/cropper.js
