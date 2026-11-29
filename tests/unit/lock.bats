load '../helpers/common'

setup() {
  decrossing_setup
  load_lib lock
  KEY=102-1
  LOCK_DIR=$DECROSSING_HOME/features/$KEY.lock
}

dead_pid() {
  sh -c 'exit 0' &
  local pid=$!
  wait "$pid"
  printf '%s\n' "$pid"
}

@test "lock_status is none when no lock exists" {
  run lock_status "$KEY" s1
  [ "$status" -eq 0 ]
  [ "$output" = none ]
}

@test "lock_acquire takes a free lock and writes owner.json" {
  run lock_acquire "$KEY" s1 "$$"
  [ "$status" -eq 0 ]
  [ "$output" = acquired ]
  [ "$(jq -r '.session_id' "$LOCK_DIR/owner.json")" = s1 ]
  [ "$(jq -r '.pid' "$LOCK_DIR/owner.json")" = "$$" ]
  [ "$(jq -r '.acquired_at' "$LOCK_DIR/owner.json")" = 2026-11-27T10:00:00.000Z ]
}

@test "lock_acquire by the same session returns mine, lock_status returns owner" {
  lock_acquire "$KEY" s1 "$$" >/dev/null
  run lock_acquire "$KEY" s1 "$$"
  [ "$status" -eq 0 ]
  [ "$output" = mine ]
  run lock_status "$KEY" s1
  [ "$output" = owner ]
}

@test "lock_acquire by another live session returns other with exit 4" {
  lock_acquire "$KEY" s1 "$$" >/dev/null
  run lock_acquire "$KEY" s2 "$$"
  [ "$status" -eq 4 ]
  [ "$output" = other ]
  run lock_status "$KEY" s2
  [ "$output" = follower ]
}

@test "AT-27 two lock_acquire calls on an abandoned lock both fail and nobody takes it over" {
  lock_acquire "$KEY" s1 "$(dead_pid)" >/dev/null
  run lock_acquire "$KEY" s2 "$$"
  [ "$status" -eq 4 ]
  [ "$output" = abandoned ]
  run lock_acquire "$KEY" s3 "$$"
  [ "$status" -eq 4 ]
  [ "$output" = abandoned ]
  [ "$(jq -r '.session_id' "$LOCK_DIR/owner.json")" = s1 ]
}

@test "lock_status reports abandoned when the owner pid is dead, also for the owner session" {
  lock_acquire "$KEY" s1 "$(dead_pid)" >/dev/null
  run lock_status "$KEY" s1
  [ "$output" = abandoned ]
}

@test "lock_status reports follower while owner.json is missing for 5 s or less, abandoned after" {
  dx_home >/dev/null
  mkdir "$LOCK_DIR"
  run lock_status "$KEY" s1
  [ "$output" = follower ]
  TZ=UTC touch -t 202601010000 "$LOCK_DIR"
  run lock_status "$KEY" s1
  [ "$output" = abandoned ]
}

@test "lock_status reports follower for an unreadable owner.json within 5 s, abandoned after" {
  dx_home >/dev/null
  mkdir "$LOCK_DIR"
  printf '{"session_id"' > "$LOCK_DIR/owner.json"
  run lock_status "$KEY" s1
  [ "$output" = follower ]
  TZ=UTC touch -t 202601010000 "$LOCK_DIR"
  run lock_status "$KEY" s1
  [ "$output" = abandoned ]
}

@test "lock_status compares the directory mtime with the real clock, not DECROSSING_NOW" {
  dx_home >/dev/null
  mkdir "$LOCK_DIR"
  DECROSSING_NOW=2099-01-01T00:00:00.000Z
  run lock_status "$KEY" s1
  [ "$output" = follower ]
}

@test "lock_acquire writes owner.json without leaving a temporary file" {
  run lock_acquire "$KEY" s1 "$$"
  [ "$output" = acquired ]
  [ "$(jq -r '.session_id' "$LOCK_DIR/owner.json")" = s1 ]
  [ -z "$(ls -A "$LOCK_DIR" | grep tmp || true)" ]
}

@test "lock_acquire refuses a pid that is not an integer" {
  run lock_acquire "$KEY" s1 watcher
  [ "$status" -eq 2 ]
  [ ! -d "$LOCK_DIR" ]
}

@test "lock_require passes for the owner and fails with exit 4 for anyone else" {
  lock_acquire "$KEY" s1 "$$" >/dev/null
  run lock_require "$KEY" s1
  [ "$status" -eq 0 ]
  run lock_require "$KEY" s2
  [ "$status" -eq 4 ]
}

@test "lock_release by a non-owner fails with exit 4 and keeps the lock" {
  lock_acquire "$KEY" s1 "$$" >/dev/null
  run lock_release "$KEY" s2
  [ "$status" -eq 4 ]
  [ -f "$LOCK_DIR/owner.json" ]
}

@test "lock_release by the owner removes owner.json and the directory" {
  lock_acquire "$KEY" s1 "$$" >/dev/null
  run lock_release "$KEY" s1
  [ "$status" -eq 0 ]
  [ ! -d "$LOCK_DIR" ]
  run lock_status "$KEY" s1
  [ "$output" = none ]
}

live_watcher() {
  local sid=$1 pid=$2
  dx_home >/dev/null
  jq -nc --arg s "$sid" --argjson p "$pid" '{session_id: $s, pid: $p, cwd: "/work", started_at: "2026-11-27T09:58:00.000Z"}' > "$DECROSSING_HOME/run/$sid.json"
  jq -nc --arg s "$sid" --argjson p 102 --argjson i 1 '{format: 1, session_id: $s, features: [{feature: {project_id: $p, iid: $i}, ref: "frontend#1"}]}' > "$DECROSSING_HOME/state/$sid.json"
}

@test "lock_unlock without a lock directory returns 1" {
  run lock_unlock "$KEY"
  [ "$status" -eq 1 ]
}

@test "lock_unlock refuses with exit 4 while the owner pid is alive" {
  lock_acquire "$KEY" s1 "$$" >/dev/null
  run lock_unlock "$KEY"
  [ "$status" -eq 4 ]
  [ -d "$LOCK_DIR" ]
}

@test "AT-27 lock_unlock removes an abandoned lock once, the second call returns 1" {
  lock_acquire "$KEY" s1 "$(dead_pid)" >/dev/null
  run lock_unlock "$KEY"
  [ "$status" -eq 0 ]
  [ ! -d "$LOCK_DIR" ]
  run lock_unlock "$KEY"
  [ "$status" -eq 1 ]
}

@test "lock_unlock refuses with exit 4 while a live watcher lists the feature" {
  lock_acquire "$KEY" s1 "$(dead_pid)" >/dev/null
  live_watcher s9 "$$"
  run lock_unlock "$KEY"
  [ "$status" -eq 4 ]
  [ -d "$LOCK_DIR" ]
}

@test "lock_unlock ignores a state file whose watcher is not live and a live watcher of another feature" {
  lock_acquire "$KEY" s1 "$(dead_pid)" >/dev/null
  live_watcher s9 "$(dead_pid)"
  jq -nc --argjson p "$$" '{session_id: "s8", pid: $p}' > "$DECROSSING_HOME/run/s8.json"
  jq -nc '{session_id: "s8", features: [{feature: {project_id: 103, iid: 4}}]}' > "$DECROSSING_HOME/state/s8.json"
  run lock_unlock "$KEY"
  [ "$status" -eq 0 ]
  [ ! -d "$LOCK_DIR" ]
}
