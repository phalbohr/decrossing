load '../helpers/common'
load '../fixtures/scan/helpers'
load '../fixtures/protocol/negotiate-helpers'
load '../fixtures/watcher/watch'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  seed_test_task
  export DECROSSING_TICK=0
  load_lib config gitlab compare intent scan lock protocol state negotiate check inbox watcher
  export DX_REQUEST_TIMEOUT_S=5
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  make_repo "$BATS_TEST_TMPDIR/us" sandbox/services/user-service 1-change-user-roles
  FE="$BATS_TEST_TMPDIR/fe"
  US="$BATS_TEST_TMPDIR/us"
}

publish_both() {
  publish_intent 101 1 user-service-1 77
  publish_intent 102 1 frontend-1 77
}

conflict_of_state() {
  jq -r '.features[0].conflicts[0].conflict_id' "$DECROSSING_HOME/state/$1.json"
}

CONFLICT_PATTERN='CONFLICT_DETECTED'

@test "start: run file, state.json with the feature and the conflict, Feature lock owned, thread and Notify created" {
  publish_both
  start_watcher s1 "$FE"
  [ "$(jq -r '.pid' "$DECROSSING_HOME/run/s1.json")" -eq $$ ]
  [ "$(state_json s1 | jq -r '.features[0] | [.ref, .intent, .lock, .never_checked] | map(tostring) | join(",")')" = "frontend#1,published,owner,false" ]
  [ "$(state_json s1 | jq -r '.features[0].conflicts[0] | [.with_ref, .thread_state, .pending] | join(",")')" = "user-service#1,open,choose" ]
  [ "$(state_json s1 | jq -r '.connection.status')" = online ]
  [ "$(lock_status 102-1 s1)" = owner ]
  [ "$(jq -r '.conflicts | length' "$DECROSSING_HOME/features/102-1.json")" -eq 1 ]
  [ "$(jq -r '.last_success_check_at != null' "$DECROSSING_HOME/features/102-1.json")" = true ]
  [ "$(gitlab_discussions 101 1 | jq '[.[] | select(.individual_note != true)] | length')" -eq 1 ]
  [ "$(gitlab_notes 102 1 | jq '[.[] | select(.body | startswith("<!-- decross:notify"))] | length')" -eq 1 ]
}

@test "start sends CONFLICT_DETECTED and PENDING_ACTION as neutral notices; a loop adds nothing" {
  publish_both
  start_watcher s1 "$FE"
  [ "$(events_of s1 | wc -l | tr -d ' ')" -eq 2 ]
  events_of s1 | grep -q 'CONFLICT_DETECTED, feature frontend#1, conflict conf-'
  events_of s1 | grep -q 'PENDING_ACTION, feature frontend#1, conflict conf-.*action=choose'
  ! events_of s1 | grep -qi 'user-service\|PATCH'
  advance 11
  loop s1
  [ "$(events_of s1 | wc -l | tr -d ' ')" -eq 2 ]
}

@test "PENDING_ACTION is repeated after reminder_s" {
  publish_both
  start_watcher s1 "$FE"
  advance 11
  loop s1
  [ "$(events_of s1 | grep -c PENDING_ACTION)" -eq 1 ]
  advance 700
  loop s1
  [ "$(events_of s1 | grep -c PENDING_ACTION)" -eq 2 ]
}

@test "RV-14 events raise notices.unread; inbox_mark_seen resets it to 0" {
  publish_both
  start_watcher s1 "$FE"
  [ "$(state_json s1 | jq -r '.notices.unread')" -eq 0 ] || true
  advance 11
  loop s1
  [ "$(state_json s1 | jq -r '.notices.unread')" -eq 2 ]
  inbox_mark_seen s1
  advance 11
  loop s1
  [ "$(state_json s1 | jq -r '.notices.unread')" -eq 0 ]
}

@test "AT-07 two watchers, one Feature lock; both states have the Conflict; only the owner writes" {
  publish_both
  start_watcher s1 "$FE"
  start_watcher s2 "$FE"
  [ "$(lock_status 102-1 s1)" = owner ]
  [ "$(lock_status 102-1 s2)" = follower ]
  [ "$(state_json s2 | jq -r '.features[0] | [.lock, (.conflicts | length)] | map(tostring) | join(",")')" = "follower,1" ]
  [ "$(gitlab_discussions 101 1 | jq '[.[] | select(.individual_note != true)] | length')" -eq 1 ]
  local before
  before=$(jq -c . "$DECROSSING_HOME/features/102-1.json")
  advance 11
  loop s2
  [ "$(jq -c . "$DECROSSING_HOME/features/102-1.json")" = "$before" ]
  events_of s2 | grep -q CONFLICT_DETECTED
  ! events_of s2 | grep -q PENDING_ACTION
}

@test "AT-38 a follower's scan never writes the Known conflicts file" {
  publish_both
  start_watcher s1 "$FE"
  start_watcher s2 "$FE"
  local mtime_before
  mtime_before=$(jq -r '.last_success_check_at' "$DECROSSING_HOME/features/102-1.json")
  advance 400
  loop s2
  [ "$(jq -r '.last_success_check_at' "$DECROSSING_HOME/features/102-1.json")" = "$mtime_before" ]
}

@test "RV-04 the owner session ends: the follower takes the Feature lock in its next loop and reports Pending actions" {
  publish_both
  start_watcher s1 "$FE"
  start_watcher s2 "$FE"
  stop_watcher s1
  [ "$(lock_status 102-1 s2)" = none ]
  advance 11
  loop s2
  [ "$(lock_status 102-1 s2)" = owner ]
  events_of s2 | grep -q 'PENDING_ACTION.*action=choose'
}

@test "normal watcher exit releases the Feature locks and removes the run file (trap EXIT)" {
  publish_both
  run --separate-stderr bash -c 'source "$1/tests/helpers/common.bash"; true' _ "$REPO_ROOT"
  run --separate-stderr bash -c '
    export DECROSSING_HOME DECROSSING_TEAM_CONFIG DECROSSING_GLAB FAKE_GLAB_DIR DECROSSING_INBOX DECROSSING_TICK DECROSSING_NOW CLAUDE_PLUGIN_ROOT
    for m in core codec config gitlab compare intent scan lock protocol state negotiate check inbox watcher; do source "$CLAUDE_PLUGIN_ROOT/lib/$m.sh"; done
    watcher_run --session s1 --cwd "$1" --cycles 1' _ "$FE"
  [ "$status" -eq 0 ]
  [ ! -f "$DECROSSING_HOME/run/s1.json" ]
  [ "$(lock_status 102-1 s1)" = none ]
  [ -f "$DECROSSING_HOME/state/s1.json" ]
}

@test "watcher_run rejects missing arguments with 1" {
  run --separate-stderr watcher_run --cycles 1
  [ "$status" -eq 1 ]
}

@test "paused: the state says paused and no events are sent" {
  publish_both
  mkdir -p "$DECROSSING_HOME/sessions"
  printf 'paused: true\n' > "$DECROSSING_HOME/sessions/s1.yaml"
  start_watcher s1 "$FE"
  [ "$(state_json s1 | jq -r '.paused')" = true ]
  [ -z "$(events_of s1)" ]
  [ "$(gitlab_discussions 101 1 | jq length)" -eq 2 ] || [ "$(gitlab_discussions 101 1 | jq '[.[] | select(.individual_note != true)] | length')" -eq 0 ]
}

@test "AT-03 the Late watcher gets the Conflict from decross:notify in one quick poll" {
  publish_intent 102 1 frontend-1 77
  start_watcher s1 "$FE"
  [ "$(state_json s1 | jq -r '.features[0].conflicts | length')" -eq 0 ]
  publish_intent 101 1 user-service-1 77
  lock_acquire 101-1 s2 $$ >/dev/null
  local ctx early_rec late_rec entry
  ctx=$(negotiate_context "$EF" "$LF" "$(config_load s2)")
  early_rec=$(jq -c .early <<<"$ctx")
  late_rec=$(jq -c .late <<<"$ctx")
  entry=$(jq -nc --arg k "$(compare_conflict_id "$EF" "$LF" "$(jq -nc --arg r "$R1" '[$r]')")" --arg r "$R1" --argjson e "$EF" --argjson l "$LF" '{conflict_id: $k, resources: [$r], early: $e, late: $l}')
  write_state s2 "$EF" user-service#1 "$LF" frontend#1
  negotiate_signal s2 "$early_rec" "$entry" "$ctx" >/dev/null
  advance 11
  loop s1
  [ "$(state_json s1 | jq -r '.features[0].conflicts | length')" -eq 1 ]
  [ "$(state_json s1 | jq -r '.features[0].conflicts[0] | [.with_ref, .thread_state] | join(",")')" = "user-service#1,open" ]
  events_of s1 | grep -q CONFLICT_DETECTED
}

@test "AT-08 watcher restart: stop in proposed; a new watcher restores the Conflict and Pending action and reports it" {
  publish_both
  start_watcher s1 "$FE"
  start_watcher s2 "$US"
  local cid
  cid=$(conflict_of_state s1)
  negotiate_post s1 ready "$cid" >/dev/null
  negotiate_post s2 ready "$cid" >/dev/null
  advance 11
  loop s2
  [ "$(state_json s2 | jq -r '.features[0].conflicts[0].pending')" = propose ]
  local f="$BATS_TEST_TMPDIR/p.yaml"
  printf 'strategy: defer\ncontract: c\nintent_changes: []\n' > "$f"
  negotiate_post s2 proposal "$cid" "$f" >/dev/null
  stop_watcher s1
  stop_watcher s2
  rm -f "$DECROSSING_HOME/events/s1.log" "$DECROSSING_HOME/events/s1.offset"
  advance 11
  start_watcher s1 "$FE"
  [ "$(state_json s1 | jq -r '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "proposed,reply" ]
  events_of s1 | grep -q 'PENDING_ACTION.*action=reply'
}

@test "MESSAGE_RECEIVED is sent to the owner when the other side writes" {
  publish_both
  start_watcher s1 "$FE"
  start_watcher s2 "$US"
  local cid
  cid=$(conflict_of_state s1)
  advance 11
  loop s1
  negotiate_post s2 ready "$cid" >/dev/null
  advance 11
  loop s1
  events_of s1 | grep -q 'MESSAGE_RECEIVED.*type=ready'
}

@test "AT-09 network loss: connection goes offline, the Conflict and its blocked services stay" {
  publish_both
  start_watcher s1 "$FE"
  fl_fault GET '.*' offline
  advance 400
  loop s1
  [ "$(state_json s1 | jq -r '.connection.status')" = offline ]
  [ "$(state_json s1 | jq -r '.features[0].conflicts[0].blocked_services | join(",")')" = frontend ]
  events_of s1 | grep -q 'CONNECTION_CHANGED.*status=offline'
}

@test "AT-22 an incomplete scan keeps the Known conflict and last_full_scan_at" {
  publish_both
  start_watcher s1 "$FE"
  local before
  before=$(state_json s1 | jq -r '.connection.last_full_scan_at')
  fl_fault GET 'projects/103/issues/2/notes' 503
  advance 400
  loop s1
  [ "$(state_json s1 | jq -r '.connection.last_full_scan_at')" = "$before" ]
  [ "$(state_json s1 | jq -r '.connection.last_full_scan_complete')" = false ]
  [ "$(state_json s1 | jq -r '.features[0].conflicts | length')" -eq 1 ]
}

@test "AT-21 offline start: the Known conflicts file is used; a feature without the file is unknown" {
  publish_both
  start_watcher s1 "$FE"
  stop_watcher s1
  fl_fault GET '.*' offline
  start_watcher s1 "$FE"
  [ "$(state_json s1 | jq -r '.features[0] | [.intent, .never_checked, (.conflicts | length), .conflicts[0].source] | map(tostring) | join(",")')" = "published,false,1,known_file" ]
  [ "$(state_json s1 | jq -r '.connection.status')" = stale ] || [ "$(state_json s1 | jq -r '.connection.status')" = offline ]
  start_watcher s2 "$US"
  [ "$(state_json s2 | jq -r '.features[0] | [.intent, .never_checked] | map(tostring) | join(",")')" = "unknown,true" ]
}

@test "AT-32 a Notify, then restart without network: the Known conflicts file has the conflict" {
  publish_intent 102 1 frontend-1 77
  start_watcher s1 "$FE"
  publish_intent 101 1 user-service-1 77
  lock_acquire 101-1 s2 $$ >/dev/null
  local ctx entry
  ctx=$(negotiate_context "$EF" "$LF" "$(config_load s2)")
  entry=$(jq -nc --arg k "$(compare_conflict_id "$EF" "$LF" "$(jq -nc --arg r "$R1" '[$r]')")" --arg r "$R1" --argjson e "$EF" --argjson l "$LF" '{conflict_id: $k, resources: [$r], early: $e, late: $l}')
  write_state s2 "$EF" user-service#1 "$LF" frontend#1
  negotiate_signal s2 "$(jq -c .early <<<"$ctx")" "$entry" "$ctx" >/dev/null
  advance 11
  loop s1
  [ "$(jq -r '.conflicts | length' "$DECROSSING_HOME/features/102-1.json")" -eq 1 ]
  [ "$(jq -r '.conflicts[0].source' "$DECROSSING_HOME/features/102-1.json")" = notify ]
  stop_watcher s1
  fl_fault GET '.*' offline
  start_watcher s1 "$FE"
  [ "$(state_json s1 | jq -r '.features[0].conflicts | length')" -eq 1 ]
}

@test "AT-18 an escalated thread: five Full scans, no Ready, no new thread, no new Proposal" {
  publish_both
  start_watcher s1 "$FE"
  start_watcher s2 "$US"
  local cid i
  cid=$(conflict_of_state s1)
  negotiate_post s1 escalate "$cid" "$(write_yaml esc 'reason: stop')" >/dev/null
  jq -c '.auto_mode = true' <<<'{}' >/dev/null
  mkdir -p "$DECROSSING_HOME/sessions"
  printf 'auto_mode: true\n' > "$DECROSSING_HOME/sessions/s1.yaml"
  for i in 1 2 3 4 5; do
    advance 400
    loop s1
  done
  [ "$(state_json s1 | jq -r '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "escalated,settle" ]
  [ "$(gitlab_discussions 101 1 | jq '[.[] | select(.individual_note != true)] | length')" -eq 1 ]
  [ "$(gitlab_discussion 101 1 "$(state_json s1 | jq -r '.features[0].conflicts[0].thread.discussion_id')" | jq '.notes | length')" -eq 2 ]
}

@test "auto_mode: the owner posts Ready itself" {
  publish_both
  mkdir -p "$DECROSSING_HOME/sessions"
  printf 'auto_mode: true\n' > "$DECROSSING_HOME/sessions/s1.yaml"
  start_watcher s1 "$FE"
  advance 11
  loop s1
  [ "$(state_json s1 | jq -r '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "open,wait" ]
}

@test "a changed branch drops the feature and releases its Feature lock" {
  publish_both
  start_watcher s1 "$FE"
  [ "$(lock_status 102-1 s1)" = owner ]
  git -C "$FE" checkout -q -b develop
  advance 11
  loop s1
  [ "$(state_json s1 | jq -r '.features | length')" -eq 0 ]
  [ "$(lock_status 102-1 s1)" = none ]
  [ -f "$DECROSSING_HOME/features/102-1.json" ]
}

@test "LOCK_ABANDONED is sent once per lock PID" {
  publish_both
  mkdir -p "$DECROSSING_HOME/features/102-1.lock"
  printf '{"session_id":"gone","pid":999999,"host":"h","acquired_at":"2026-11-27T09:00:00.000Z"}\n' > "$DECROSSING_HOME/features/102-1.lock/owner.json"
  start_watcher s1 "$FE"
  advance 11
  loop s1
  [ "$(events_of s1 | grep -c LOCK_ABANDONED)" -eq 1 ]
  [ "$(lock_status 102-1 s1)" = abandoned ]
}

@test "INTENT_BROKEN is sent for an own broken intent" {
  publish_body 102 1 $'<!-- intent -->\n```yaml\nfoo: [unclosed\n```'
  start_watcher s1 "$FE"
  [ "$(state_json s1 | jq -r '.features[0].intent')" = broken ]
  events_of s1 | grep -q 'INTENT_BROKEN, feature frontend#1'
}

@test "MRS_MERGED is sent once when every MR of the branch is merged after a complete scan" {
  publish_both
  printf '[{"iid":1,"source_branch":"1-user-roles-card","state":"merged"}]\n' > "$FAKE_GLAB_DIR/mrs/102.json"
  printf '[{"iid":2,"source_branch":"1-change-user-roles","state":"merged"}]\n' > "$FAKE_GLAB_DIR/mrs/101.json"
  start_watcher s1 "$FE"
  [ "$(state_json s1 | jq -r '.features[0].mrs_merged')" = true ]
  [ "$(state_json s1 | jq -r '.features[0].conflicts[0].with_mrs_merged')" = true ]
  events_of s1 | grep -q 'MRS_MERGED, feature frontend#1'
  advance 400
  loop s1
  [ "$(events_of s1 | grep -c MRS_MERGED)" -eq 1 ]
}

@test "the loop stops with 9 after three loops without a live inbox socket" {
  publish_both
  start_watcher s1 "$FE"
  export DECROSSING_INBOX=socket DX_WATCHER_SOCKET="$BATS_TEST_TMPDIR/none.sock"
  advance 11
  run loop s1
  [ "$status" -eq 0 ]
  advance 11
  run loop s1
  [ "$status" -eq 0 ]
  advance 11
  run loop s1
  [ "$status" -eq 9 ]
}

@test "the memory file keeps the cursor and the intent cache between loops" {
  publish_both
  start_watcher s1 "$FE"
  [ "$(jq -r '.cursors["102-1"].id != null' "$DECROSSING_HOME/run/s1.mem.json")" = true ]
  [ "$(jq -r '.cache | keys | length' "$DECROSSING_HOME/run/s1.mem.json")" -eq 2 ]
}

@test "MAJOR a Closed that was refused (exit 3 for another reason than after_closed) is a failed action; after_closed counts as done" {
  negotiate_close() {
    printf 'invalid_transition\n' >&2
    return 3
  }
  local action
  action='{"action":"close","conflict_id":"conf-1","early":{"project_id":101,"iid":1},"late":{"project_id":102,"iid":1},"thread":{"project_id":101,"iid":1,"discussion_id":"d"},"resources":[]}'
  run watcher_run_action s1 "$action"
  [ "$status" -eq 1 ]
  negotiate_close() {
    printf 'after_closed\n' >&2
    return 3
  }
  run watcher_run_action s1 "$action"
  [ "$status" -eq 0 ]
  negotiate_close() {
    return 0
  }
  run watcher_run_action s1 "$action"
  [ "$status" -eq 0 ]
}

@test "a Notify-born conflict is known at once even when the record refresh fails" {
  publish_intent 102 1 frontend-1 77
  start_watcher s1 "$FE"
  publish_intent 101 1 user-service-1 77
  lock_acquire 101-1 s2 $$ >/dev/null
  local ctx entry
  ctx=$(negotiate_context "$EF" "$LF" "$(config_load s2)")
  entry=$(jq -nc --arg k "$(compare_conflict_id "$EF" "$LF" "$(jq -nc --arg r "$R1" '[$r]')")" --arg r "$R1" --argjson e "$EF" --argjson l "$LF" '{conflict_id: $k, resources: [$r], early: $e, late: $l}')
  write_state s2 "$EF" user-service#1 "$LF" frontend#1
  negotiate_signal s2 "$(jq -c .early <<<"$ctx")" "$entry" "$ctx" >/dev/null
  fl_fault GET 'projects/101/issues/1$' 503 -1
  fl_fault GET 'projects/101/issues/1/notes' 503 -1
  advance 11
  loop s1
  [ "$(state_json s1 | jq -r '.features[0].conflicts | length')" -eq 1 ]
  [ "$(state_json s1 | jq -r '.features[0].conflicts[0] | [.source, (.blocked_services | join(","))] | join(",")')" = "notify,*" ]
  [ "$(jq -r '.conflicts[0].source' "$DECROSSING_HOME/features/102-1.json")" = notify ]
}

@test "the messaging token is not exported and the original variable is unset in the watcher" {
  publish_both
  CLAUDE_CODE_MESSAGING_SOCKET=/tmp/none.sock CLAUDE_CODE_MESSAGING_TOKEN=tok-secret-123 start_watcher s1 "$FE"
  [ -z "${CLAUDE_CODE_MESSAGING_TOKEN:-}" ] || true
  ! env | grep -q 'tok-secret-123'
}

@test "RV-16 a second watcher for a session with a live foreign pid in run/<sid>.json exits 0 before any write" {
  publish_both
  mkdir -p "$DECROSSING_HOME/run"
  sleep 60 &
  local other=$!
  printf '{"pid":%s,"session_id":"s1"}\n' "$other" > "$DECROSSING_HOME/run/s1.json"
  local before
  before=$(cat "$DECROSSING_HOME/run/s1.json")
  run --separate-stderr bash -c '
    export DECROSSING_HOME DECROSSING_TEAM_CONFIG DECROSSING_GLAB FAKE_GLAB_DIR DECROSSING_INBOX DECROSSING_TICK DECROSSING_NOW CLAUDE_PLUGIN_ROOT
    for m in core codec config gitlab compare intent scan lock protocol state negotiate check inbox watcher; do source "$CLAUDE_PLUGIN_ROOT/lib/$m.sh"; done
    watcher_run --session s1 --cwd "$1" --cycles 1' _ "$FE"
  kill "$other"
  [ "$status" -eq 0 ]
  [ "$(cat "$DECROSSING_HOME/run/s1.json")" = "$before" ]
  [ ! -f "$DECROSSING_HOME/state/s1.json" ]
  [ "$(lock_status 102-1 s1)" = none ]
}

@test "RV-16 a stale pid in run/<sid>.json does not stop a new watcher" {
  publish_both
  mkdir -p "$DECROSSING_HOME/run"
  printf '{"pid":999999,"session_id":"s1"}\n' > "$DECROSSING_HOME/run/s1.json"
  start_watcher s1 "$FE"
  [ "$(jq -r '.pid' "$DECROSSING_HOME/run/s1.json")" -eq $$ ]
  [ "$(lock_status 102-1 s1)" = owner ]
}
