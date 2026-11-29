advance() {
  DECROSSING_NOW=$(jq -rn --arg t "$DECROSSING_NOW" --argjson s "$1" '($t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) + $s | strftime("%Y-%m-%dT%H:%M:%S.000Z")')
  export DECROSSING_NOW
}

state_json() {
  cat "$DECROSSING_HOME/state/$1.json"
}

events_of() {
  cat "$DECROSSING_HOME/events/$1.log" 2>/dev/null || true
}

start_watcher() {
  local sid=$1 cwd=$2
  DECROSSING_SESSION_ID=$sid watcher_init "$sid" "$cwd"
}

loop() {
  local sid=$1
  DECROSSING_SESSION_ID=$sid watcher_loop_once "$(watcher_mem_path "$sid")"
}

stop_watcher() {
  watcher_cleanup "$1"
}
