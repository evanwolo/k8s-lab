#!/usr/bin/env bash
# Execute the actual notebook cells, in order, without a second command list.
set -euo pipefail
cd "$(dirname "$0")/.."
if test -e .lab/cluster-id; then
    printf 'Rehearsal needs a clean lab. Save work, then run: bash lab.sh cleanup\n' >&2
    exit 1
fi
script=$(mktemp)
trap 'rm -f "$script"' EXIT
printf 'set -euo pipefail\n' > "$script"
awk '
    /^```bash/ { inside=1; count++; print "printf '\''\\nRunning cell " count "\\n'\''"; next }
    /^```/ { inside=0 }
    inside { print }
    END { if (count < 10) exit 1 }
' RUNBOOK.md >> "$script"
bash "$script"
printf '\nAll executable runbook cells passed. Final cluster retained for inspection.\n'
