#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
if [[ -f $root/tests/live/.env ]]; then
  set -a
  source "$root/tests/live/.env"
  set +a
fi
: "${DECROSSING_SANDBOX_GROUP:?set DECROSSING_SANDBOX_GROUP}"
export LIVE_IDS_FILE
LIVE_IDS_FILE=$(mktemp)
trap 'rm -f "$LIVE_IDS_FILE"' EXIT
enc=$(jq -rn --arg v "$DECROSSING_SANDBOX_GROUP" '$v | @uri')
glab api "groups/$enc/projects?include_subgroups=true&per_page=100" | jq -r '.[].id' > "$LIVE_IDS_FILE"
export DECROSSING_GLAB=$root/tests/live/glab-guard
source "$root/tests/live/helpers.bash"
live_reset
printf 'sandbox reset: all user notes removed\n'
