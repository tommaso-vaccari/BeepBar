#!/bin/bash
set -euo pipefail
exec "$(dirname "${BASH_SOURCE[0]}")/render-reference.sh" --motion "$@"
