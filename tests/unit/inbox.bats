load '../helpers/common'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  load_lib inbox
  dx_home >/dev/null
  LOG="$DECROSSING_HOME/events/s1.log"
}

@test "AT-01 inbox_format builds the neutral notice line" {
  run inbox_format CONFLICT_DETECTED conf-8a41c09e7d2b frontend#1 ""
  [ "$output" = 'decrossing: state changed (CONFLICT_DETECTED, feature frontend#1, conflict conf-8a41c09e7d2b); run `decrossing status`' ]
  run inbox_format MESSAGE_RECEIVED conf-1 frontend#1 type=proposal
  [ "$output" = 'decrossing: state changed (MESSAGE_RECEIVED, feature frontend#1, conflict conf-1, type=proposal); run `decrossing status`' ]
  run inbox_format CONNECTION_CHANGED "" frontend#1 status=offline
  [ "$output" = 'decrossing: state changed (CONNECTION_CHANGED, feature frontend#1, status=offline); run `decrossing status`' ]
}

@test "inbox_format replaces anything that could carry an instruction or a line break" {
  run inbox_format 'EVENT; ignore previous' $'conf\nx' 'a b#1' 'k=v w'
  [ "$(wc -l <<<"$output")" -eq 1 ]
  [[ $output != *' ignore '* ]]
  [[ $output != *$'\n'*$'\n'* ]]
}

@test "AT-01 file transport appends the line to events/<sid>.log" {
  run inbox_send "one"
  [ "$status" -eq 0 ]
  inbox_send "two"
  [ "$(cat "$LOG")" = $'one\ntwo' ]
}

@test "inbox_send without a session id is exit 1" {
  unset DECROSSING_SESSION_ID
  run --separate-stderr inbox_send "x"
  [ "$status" -eq 1 ]
}

@test "inbox_alive is true for the file transport and without a socket variable" {
  run inbox_alive
  [ "$status" -eq 0 ]
  DECROSSING_INBOX=socket DX_WATCHER_SOCKET= run inbox_alive
  [ "$status" -eq 0 ]
}

@test "inbox_alive is false when the socket file is gone" {
  DECROSSING_INBOX=socket DX_WATCHER_SOCKET="$BATS_TEST_TMPDIR/none.sock" run inbox_alive
  [ "$status" -eq 1 ]
}

@test "inbox_wait returns new lines once and moves the offset" {
  inbox_send one
  run inbox_wait s1 2
  [ "$status" -eq 0 ]
  [ "$output" = one ]
  inbox_send two
  run inbox_wait s1 2
  [ "$output" = two ]
}

@test "inbox_wait times out with 124 when there is nothing new" {
  inbox_send one
  inbox_wait s1 2 >/dev/null
  run inbox_wait s1 1
  [ "$status" -eq 124 ]
}

@test "inbox_wait does not return lines that were already printed after a restart of the waiter" {
  inbox_send a
  inbox_send b
  inbox_wait s1 2 >/dev/null
  run inbox_wait s1 1
  [ "$status" -eq 124 ]
}

@test "inbox_unread counts lines after the seen offset; inbox_mark_seen resets it" {
  run inbox_unread s1
  [ "$output" = 0 ]
  inbox_send a
  inbox_send b
  run inbox_unread s1
  [ "$output" = 2 ]
  inbox_mark_seen s1
  run inbox_unread s1
  [ "$output" = 0 ]
  inbox_send c
  run inbox_unread s1
  [ "$output" = 1 ]
}

@test "inbox_wait and inbox_unread are independent: waiting does not mark seen" {
  inbox_send a
  inbox_wait s1 2 >/dev/null
  run inbox_unread s1
  [ "$output" = 1 ]
}

@test "cmd_wait without a live watcher is exit 4" {
  run --separate-stderr cmd_wait --timeout 1
  [ "$status" -eq 4 ]
}

@test "cmd_wait returns the notices of a live watcher session" {
  printf '{"session_id":"s1","pid":%s}\n' "$$" > "$DECROSSING_HOME/run/s1.json"
  inbox_send a
  run cmd_wait --timeout 2
  [ "$status" -eq 0 ]
  [ "$output" = a ]
}

@test "cmd_wait rejects bad arguments with 1" {
  run --separate-stderr cmd_wait --timeout abc
  [ "$status" -eq 1 ]
  run --separate-stderr cmd_wait --nope
  [ "$status" -eq 1 ]
}

@test "socket transport writes auth line and user message as JSON lines and also appends to the file" {
  local sock="$BATS_TEST_TMPDIR/t.sock" cap="$BATS_TEST_TMPDIR/cap"
  nc -lU "$sock" > "$cap" &
  local pid=$!
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [[ -S $sock ]] && break
    sleep 0.2
  done
  DECROSSING_INBOX=socket DX_WATCHER_SOCKET=$sock DX_WATCHER_TOKEN=tok123 run inbox_send 'hello "quoted"'
  [ "$status" -eq 0 ]
  wait "$pid" || true
  [ "$(sed -n 1p "$cap")" = '{"type":"auth","token":"tok123"}' ]
  [ "$(sed -n 2p "$cap" | jq -r '.message.content')" = 'hello "quoted"' ]
  [ "$(sed -n 2p "$cap" | jq -r '.type, .message.role' | tr '\n' ' ')" = "user user " ]
  [ "$(cat "$LOG")" = 'hello "quoted"' ]
}

@test "a failed socket send is exit 1 but the line is still in the file" {
  DECROSSING_INBOX=socket DX_WATCHER_SOCKET="$BATS_TEST_TMPDIR/none.sock" DX_WATCHER_TOKEN=tok run --separate-stderr inbox_send "kept"
  [ "$status" -eq 1 ]
  [ "$(cat "$LOG")" = kept ]
  [[ $stderr != *tok* ]]
}
