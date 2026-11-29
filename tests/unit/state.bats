load '../helpers/common'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  load_lib config lock state
  export DX_MUTEX_TRIES=6
  lock_acquire 102-1 s1 $$ >/dev/null
}

@test "state_write then state_read round-trips a state file" {
  printf '{"a":1}\n' | state_write s1
  run state_read s1
  [ "$output" = '{"a":1}' ]
}

@test "state_read of a missing file is exit 1" {
  run state_read nope
  [ "$status" -eq 1 ]
}

@test "state_write leaves no temp file" {
  printf '{}\n' | state_write s1
  [ -z "$(ls "$DECROSSING_HOME/state" | grep tmp || true)" ]
}

@test "state_known_read of a missing file is the default document" {
  run state_known_read 102-1
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.format, .feature, .last_success_check_at, .publishing, .conflicts]' <<<"$output")" = '[1,{"project_id":102,"iid":1},null,null,[]]' ]
}

@test "state_known_update changes the document under the lock owner and returns it" {
  run state_known_update 102-1 s1 '.branch = $b' --arg b 1-x
  [ "$status" -eq 0 ]
  [ "$(jq -r .branch <<<"$output")" = 1-x ]
  [ "$(jq -r .branch "$DECROSSING_HOME/features/102-1.json")" = 1-x ]
  [ ! -d "$DECROSSING_HOME/features/102-1.json.mutex" ]
}

@test "state_known_update by a session that is not the lock owner is exit 4" {
  run --separate-stderr state_known_update 102-1 s2 '.branch = "x"'
  [ "$status" -eq 4 ]
  [ ! -f "$DECROSSING_HOME/features/102-1.json" ]
}

@test "state_known_update with an invalid filter fails and writes nothing" {
  run --separate-stderr state_known_update 102-1 s1 '.branch = ('
  [ "$status" -eq 7 ]
  [ ! -f "$DECROSSING_HOME/features/102-1.json" ]
  [ ! -d "$DECROSSING_HOME/features/102-1.json.mutex" ]
}

@test "state_known_update does not take over a fresh mutex of a dead process (it may be a new owner still writing)" {
  mkdir -p "$DECROSSING_HOME/features/102-1.json.mutex"
  printf '999999\n' > "$DECROSSING_HOME/features/102-1.json.mutex/pid"
  run --separate-stderr state_known_update 102-1 s1 '.branch = "y"'
  [ "$status" -eq 7 ]
}

@test "state_known_update takes over a mutex of a dead process that is older than the stale limit" {
  mkdir -p "$DECROSSING_HOME/features/102-1.json.mutex"
  printf '999999\n' > "$DECROSSING_HOME/features/102-1.json.mutex/pid"
  touch -t 200001010000 "$DECROSSING_HOME/features/102-1.json.mutex"
  run state_known_update 102-1 s1 '.branch = "y"'
  [ "$status" -eq 0 ]
}

@test "state_known_update times out with 7 on a mutex of a live process" {
  mkdir -p "$DECROSSING_HOME/features/102-1.json.mutex"
  printf '%s\n' "$$" > "$DECROSSING_HOME/features/102-1.json.mutex/pid"
  run --separate-stderr state_known_update 102-1 s1 '.branch = "y"'
  [ "$status" -eq 7 ]
  [ -d "$DECROSSING_HOME/features/102-1.json.mutex" ]
}

@test "RV-03 two processes update one Known conflicts file at once: no conflict and no publishing is lost" {
  export DX_MUTEX_TRIES=400
  local i
  (
    for i in 1 2 3 4 5 6 7 8; do
      state_known_update 102-1 s1 '.conflicts += [{conflict_id: $c}]' --arg c "w$i" >/dev/null
    done
  ) &
  local a=$!
  (
    for i in 1 2 3 4 5 6 7 8; do
      state_known_update 102-1 s1 '.conflicts += [{conflict_id: $c}] | .publishing = {pid: 1, started_at: "t"}' --arg c "p$i" >/dev/null
    done
  ) &
  local b=$!
  wait "$a" "$b"
  [ "$(jq '.conflicts | length' "$DECROSSING_HOME/features/102-1.json")" -eq 16 ]
  [ "$(jq -r '.publishing.pid' "$DECROSSING_HOME/features/102-1.json")" -eq 1 ]
}

known_with() {
  jq -nc '{format: 1, conflicts: [
    {conflict_id: "conf-a", resources: ["x"], found_at: "2026-11-27T10:00:00.000Z", source: "notify", thread: null},
    {conflict_id: "conf-b", resources: ["y"], found_at: "2026-11-27T10:00:00.000Z", source: "full"}]}'
}

@test "state_known_merge adds new conflicts at once and keeps found_at and source of known ones" {
  local ev
  ev='[{"conflict_id":"conf-a","resources":["x","x2"],"thread":{"discussion_id":"d"},"found_at":"2026-11-27T11:00:00.000Z","source":"full"},{"conflict_id":"conf-c","resources":["z"],"found_at":"2026-11-27T11:00:00.000Z","source":"full"}]'
  run state_known_merge "$(known_with)" "$ev" '[]'
  [ "$(jq -r '.conflicts | map(.conflict_id) | join(",")' <<<"$output")" = "conf-a,conf-b,conf-c" ]
  [ "$(jq -r '.conflicts[0] | [.found_at, .source, (.resources | length), .thread.discussion_id] | join(",")' <<<"$output")" = "2026-11-27T10:00:00.000Z,notify,2,d" ]
}

@test "state_known_merge removes a conflict only when its id is closable" {
  run state_known_merge "$(known_with)" '[]' '["conf-b"]'
  [ "$(jq -r '.conflicts | map(.conflict_id) | join(",")' <<<"$output")" = "conf-a" ]
  run state_known_merge "$(known_with)" '[]' '[]'
  [ "$(jq '.conflicts | length' <<<"$output")" -eq 2 ]
}

@test "state_known_find lists feature keys by branch and remote path" {
  printf '{"branch":"1-x","repo_remotes":[{"remote_path":"a/b","project_id":1,"service":"b"}]}\n' > "$DECROSSING_HOME/features/1-1.json"
  printf '{"branch":"2-y","repo_remotes":[{"remote_path":"a/b","project_id":1,"service":"b"}]}\n' > "$DECROSSING_HOME/features/1-2.json"
  printf '{"branch":"1-x","repo_remotes":[{"remote_path":"a/c","project_id":2,"service":"c"}]}\n' > "$DECROSSING_HOME/features/2-1.json"
  run state_known_find a/b 1-x
  [ "$output" = "1-1" ]
  run state_known_find a/zzz 1-x
  [ -z "$output" ]
}

@test "state_scope_read is null before a write; state_scope_write adds written_at" {
  run state_scope_read
  [ "$output" = null ]
  printf '{"projects":[{"id":1}],"sources":[]}\n' | state_scope_write
  run state_scope_read
  [ "$(jq -r '.projects[0].id, .written_at' <<<"$output" | tr '\n' ' ')" = "1 2026-11-27T10:00:00.000Z " ]
}

rec() {
  jq -nc --argjson p "$1" --argjson i "$2" --argjson n "$3" --arg u "$4" '{feature: {project_id: $p, iid: $i}, note_id: $n, updated_at: $u, status: "active"}'
}

scan_with() {
  jq -nc --argjson recs "$1" --argjson complete "$2" --arg at "$3" --arg fin "${4:-$3}" '{intents: $recs, complete: $complete, started_at: $at, finished_at: $fin}'
}

@test "state_merge_intents stores records, newer or equal replaces, older is ignored" {
  local cache
  cache=$(state_merge_intents '{}' "$(scan_with "[$(rec 1 1 10 2026-11-27T10:00:05.000Z)]" true 2026-11-27T10:00:10.000Z)")
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$cache")" -eq 10 ]
  cache=$(state_merge_intents "$cache" "$(scan_with "[$(rec 1 1 11 2026-11-27T10:00:09.000Z)]" true 2026-11-27T10:00:20.000Z)")
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$cache")" -eq 11 ]
  cache=$(state_merge_intents "$cache" "$(scan_with "[$(rec 1 1 10 2026-11-27T10:00:01.000Z)]" true 2026-11-27T10:00:30.000Z)")
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$cache")" -eq 11 ]
}

@test "state_merge_intents keeps the latest record of an issue with several records" {
  local cache
  cache=$(state_merge_intents '{}' "$(scan_with "[$(rec 1 1 10 2026-11-27T10:00:05.000Z),$(rec 1 1 12 2026-11-27T10:00:06.000Z)]" true 2026-11-27T10:00:10.000Z)")
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$cache")" -eq 12 ]
}

@test "state_merge_intents removes a key only for a complete scan that started after the observation" {
  local cache
  cache=$(state_merge_intents '{}' "$(scan_with "[$(rec 1 1 10 2026-11-27T10:00:05.000Z)]" true 2026-11-27T10:00:10.000Z)")
  local after
  after=$(state_merge_intents "$cache" "$(scan_with '[]' true 2026-11-27T10:01:00.000Z)")
  [ "$(jq -c '.["1-1"].record' <<<"$after")" = null ]
  after=$(state_merge_intents "$cache" "$(scan_with '[]' false 2026-11-27T10:01:00.000Z)")
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$after")" -eq 10 ]
}

@test "AT-23 an older Full scan result does not remove an intent that the quick poll found later" {
  local cache
  cache=$(state_merge_quick '{}' "[$(rec 1 1 10 2026-11-27T10:00:05.000Z)]" 2026-11-27T10:00:30.000Z)
  cache=$(state_merge_intents "$cache" "$(scan_with '[]' true 2026-11-27T10:00:20.000Z)")
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$cache")" -eq 10 ]
}

@test "state_merge_quick keeps a newer cached record against an older quick record" {
  local cache
  cache=$(state_merge_quick '{}' "[$(rec 1 1 10 2026-11-27T10:00:05.000Z)]" 2026-11-27T10:00:06.000Z)
  cache=$(state_merge_quick "$cache" "[$(rec 1 1 9 2026-11-27T10:00:01.000Z)]" 2026-11-27T10:00:07.000Z)
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$cache")" -eq 10 ]
}

status_of() {
  state_connection_status "$1" '{"quick_poll_stale_s":60,"full_scan_stale_factor":2,"full_scan_interval_s":300}'
}

@test "state_connection_status: first match wins" {
  local fresh='"2026-11-27T09:59:50.000Z"'
  [ "$(status_of '{"no_access":true,"offline":true,"own_polls":{},"last_full_scan_at":null}')" = no_access ]
  [ "$(status_of '{"no_access":false,"offline":true,"own_polls":{},"last_full_scan_at":null}')" = offline ]
  [ "$(status_of "{\"own_polls\":{\"1-1\":\"2026-11-27T09:58:00.000Z\"},\"last_full_scan_at\":$fresh}")" = stale ]
  [ "$(status_of "{\"own_polls\":{\"1-1\":null},\"last_full_scan_at\":$fresh}")" = stale ]
  [ "$(status_of '{"own_polls":{},"last_full_scan_at":null}')" = stale ]
  [ "$(status_of '{"own_polls":{},"last_full_scan_at":"2026-11-27T09:40:00.000Z"}')" = stale ]
  [ "$(status_of "{\"own_polls\":{\"1-1\":$fresh},\"last_full_scan_at\":\"2026-11-27T09:55:00.000Z\"}")" = online ]
}

@test "state_delete_session removes the session files and keeps Known conflicts files" {
  local home=$DECROSSING_HOME
  dx_home >/dev/null
  touch "$home/state/s1.json" "$home/state/s1.hook.json" "$home/state/s1.hookmem.json" "$home/sessions/s1.yaml" "$home/events/s1.log" "$home/events/s1.offset" "$home/events/s1.seen" "$home/features/1-1.json"
  state_delete_session s1
  [ "$(find "$home/state" "$home/sessions" "$home/events" -type f | wc -l | tr -d ' ')" -eq 0 ]
  [ -f "$home/features/1-1.json" ]
}

@test "state_merge_intents keeps an older active record when a newer released note exists" {
  local rel act cache
  act=$(rec 1 1 10 2026-11-27T10:00:05.000Z)
  rel=$(jq -c '.note_id = 12 | .status = "released" | .updated_at = "2026-11-27T10:00:09.000Z"' <<<"$act")
  cache=$(state_merge_intents '{}' "$(scan_with "[$act,$rel]" true 2026-11-27T10:00:10.000Z)")
  [ "$(jq -r '.["1-1"].record | [.note_id, .status] | join(",")' <<<"$cache")" = "10,active" ]
}

@test "state_merge_intents takes the latest released record when there is no active one" {
  local rel1 rel2 cache
  rel1=$(jq -c '.status = "released"' <<<"$(rec 1 1 10 2026-11-27T10:00:05.000Z)")
  rel2=$(jq -c '.note_id = 12 | .updated_at = "2026-11-27T10:00:09.000Z"' <<<"$rel1")
  cache=$(state_merge_intents '{}' "$(scan_with "[$rel1,$rel2]" true 2026-11-27T10:00:10.000Z)")
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$cache")" -eq 12 ]
}

@test "state_merge_quick prefers the active record of an issue" {
  local act rel cache
  act=$(rec 1 1 10 2026-11-27T10:00:05.000Z)
  rel=$(jq -c '.note_id = 12 | .status = "released" | .updated_at = "2026-11-27T10:00:09.000Z"' <<<"$act")
  cache=$(state_merge_quick '{}' "[$act,$rel]" 2026-11-27T10:00:30.000Z)
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$cache")" -eq 10 ]
}

@test "M6-fix2 a record is stamped with the scan finish: a later scan that started before that finish does not drop it" {
  local cache after
  cache=$(state_merge_intents '{}' "$(scan_with "[$(rec 1 1 10 2026-11-27T10:00:05.000Z)]" true 2026-11-27T10:00:10.000Z 2026-11-27T10:00:14.000Z)")
  [ "$(jq -r '.["1-1"].observed_at' <<<"$cache")" = 2026-11-27T10:00:14.000Z ]
  after=$(state_merge_intents "$cache" "$(scan_with '[]' true 2026-11-27T10:00:12.000Z 2026-11-27T10:00:16.000Z)")
  [ "$(jq -r '.["1-1"].record.note_id' <<<"$after")" -eq 10 ]
  after=$(state_merge_intents "$cache" "$(scan_with '[]' true 2026-11-27T10:00:20.000Z 2026-11-27T10:00:24.000Z)")
  [ "$(jq -c '.["1-1"].record' <<<"$after")" = null ]
}
