load '../helpers/common'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  load_lib config lock state inbox session
  dx_home >/dev/null
  PLUGIN="$BATS_TEST_TMPDIR/plugin"
  mkdir -p "$PLUGIN/bin"
  cat > "$PLUGIN/bin/decrossing" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$DECROSSING_HOME/fake-watcher.args"
printf 'socket=%s token_set=%s\n' "${CLAUDE_CODE_MESSAGING_SOCKET:-}" "${CLAUDE_CODE_MESSAGING_TOKEN:+yes}" > "$DECROSSING_HOME/fake-watcher.env"
SH
  chmod +x "$PLUGIN/bin/decrossing"
  export CLAUDE_PLUGIN_ROOT=$PLUGIN
  INPUT='{"session_id":"s1","cwd":"/work/x","source":"startup"}'
}

started() {
  local i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [[ -f $DECROSSING_HOME/fake-watcher.args ]] && return 0
    sleep 0.1
  done
  return 1
}

@test "session_start starts a detached watcher with the session id and cwd, prints nothing" {
  run bash -c 'source "$1/lib/core.sh"; source "$1/lib/codec.sh"; source "$1/lib/config.sh"; source "$1/lib/session.sh"; printf "%s" "$2" | session_start' _ "$REPO_ROOT" "$INPUT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  started
  [ "$(cat "$DECROSSING_HOME/fake-watcher.args")" = "watcher run --session s1 --cwd /work/x" ]
}

@test "session_start passes the socket variables only through the environment" {
  CLAUDE_CODE_MESSAGING_SOCKET=/tmp/cc-socks/1.sock CLAUDE_CODE_MESSAGING_TOKEN=secret session_start <<<"$INPUT"
  started
  [ "$(cat "$DECROSSING_HOME/fake-watcher.env")" = "socket=/tmp/cc-socks/1.sock token_set=yes" ]
  [[ $(cat "$DECROSSING_HOME/fake-watcher.args") != *secret* ]]
  ! grep -rq secret "$DECROSSING_HOME" --include='*.log' --include='*.json' 2>/dev/null
}

@test "session_start writes DECROSSING_SESSION_ID to CLAUDE_ENV_FILE" {
  CLAUDE_ENV_FILE="$BATS_TEST_TMPDIR/envfile" session_start <<<"$INPUT"
  [ "$(cat "$BATS_TEST_TMPDIR/envfile")" = "export DECROSSING_SESSION_ID=s1" ]
}

@test "session_start does nothing when the Scope is empty" {
  printf 'scope:\n  groups: []\n  projects: []\n  exclude: []\n' > "$DECROSSING_TEAM_CONFIG"
  session_start <<<"$INPUT"
  sleep 0.5
  [ ! -f "$DECROSSING_HOME/fake-watcher.args" ]
}

@test "session_start does nothing when paused" {
  mkdir -p "$DECROSSING_HOME/sessions"
  printf 'paused: true\n' > "$DECROSSING_HOME/sessions/s1.yaml"
  session_start <<<"$INPUT"
  sleep 0.5
  [ ! -f "$DECROSSING_HOME/fake-watcher.args" ]
}

@test "session_start does not start a second watcher when the run file has a live PID" {
  printf '{"session_id":"s1","pid":%s}\n' "$$" > "$DECROSSING_HOME/run/s1.json"
  session_start <<<"$INPUT"
  sleep 0.5
  [ ! -f "$DECROSSING_HOME/fake-watcher.args" ]
}

@test "session_start starts a new watcher when the run file PID is dead" {
  printf '{"session_id":"s1","pid":999999}\n' > "$DECROSSING_HOME/run/s1.json"
  session_start <<<"$INPUT"
  started
}

@test "session_start and session_end always exit 0, also on garbage input" {
  run session_start <<<"not json"
  [ "$status" -eq 0 ]
  run session_end <<<"not json"
  [ "$status" -eq 0 ]
  run session_start <<<""
  [ "$status" -eq 0 ]
}

@test "session_end stops the watcher by the run file and removes the session files, keeping Known conflicts files" {
  sleep 30 &
  local pid=$!
  printf '{"session_id":"s1","pid":%s}\n' "$pid" > "$DECROSSING_HOME/run/s1.json"
  touch "$DECROSSING_HOME/state/s1.json" "$DECROSSING_HOME/events/s1.log" "$DECROSSING_HOME/features/1-1.json"
  session_end <<<'{"session_id":"s1","reason":"clear"}'
  ! kill -0 "$pid" 2>/dev/null
  [ ! -f "$DECROSSING_HOME/state/s1.json" ]
  [ ! -f "$DECROSSING_HOME/events/s1.log" ]
  [ -f "$DECROSSING_HOME/features/1-1.json" ]
}

@test "session_end without a run file removes the session files and does not fail" {
  touch "$DECROSSING_HOME/state/s1.json"
  run session_end <<<'{"session_id":"s1"}'
  [ "$status" -eq 0 ]
  [ ! -f "$DECROSSING_HOME/state/s1.json" ]
}

@test "session_end does not read the messaging variables" {
  unset CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN
  run session_end <<<'{"session_id":"s1"}'
  [ "$status" -eq 0 ]
}

@test "MINOR session_end kills a watcher that does not exit within the grace time, then removes the files" {
  bash -c 'trap "" TERM; sleep 30' &
  local pid=$!
  printf '{"session_id":"s1","pid":%s}\n' "$pid" > "$DECROSSING_HOME/run/s1.json"
  touch "$DECROSSING_HOME/state/s1.json"
  session_end <<<'{"session_id":"s1","reason":"clear"}'
  ! kill -0 "$pid" 2>/dev/null
  [ ! -f "$DECROSSING_HOME/state/s1.json" ]
}

@test "MINOR after a SIGKILL session_end releases the Feature locks of the session" {
  bash -c 'trap "" TERM; sleep 30' &
  local pid=$!
  printf '{"session_id":"s1","pid":%s}\n' "$pid" > "$DECROSSING_HOME/run/s1.json"
  mkdir -p "$DECROSSING_HOME/features/102-1.lock" "$DECROSSING_HOME/features/103-1.lock"
  printf '{"session_id":"s1","pid":%s}\n' "$pid" > "$DECROSSING_HOME/features/102-1.lock/owner.json"
  printf '{"session_id":"other","pid":%s}\n' "$$" > "$DECROSSING_HOME/features/103-1.lock/owner.json"
  session_end <<<'{"session_id":"s1","reason":"clear"}'
  ! kill -0 "$pid" 2>/dev/null
  [ ! -d "$DECROSSING_HOME/features/102-1.lock" ]
  [ -d "$DECROSSING_HOME/features/103-1.lock" ]
}
