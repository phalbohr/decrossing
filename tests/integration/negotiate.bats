load '../helpers/common'
load '../fixtures/scan/helpers'
load '../fixtures/protocol/negotiate-helpers'

bats_require_minimum_version 1.5.0

setup_file() {
  export BATS_TEST_TMPDIR="$BATS_FILE_TMPDIR/build"
  mkdir -p "$BATS_TEST_TMPDIR"
  decrossing_setup
  seed_test_task
  load_lib config gitlab compare intent scan lock protocol state negotiate
  export DX_REQUEST_TIMEOUT_S=5
  publish_intent 101 1 user-service-1
  publish_intent 102 1 frontend-1
  lock_acquire 101-1 s1 $$ >/dev/null
  lock_acquire 102-1 s2 $$ >/dev/null
  CTX0=$(negotiate_context "$EF" "$LF" "$(cfg)")
  ER=$(jq -c '.early' <<<"$CTX0")
  LR=$(jq -c '.late' <<<"$CTX0")
  printf '%s\n' "$ER" > "$BATS_FILE_TMPDIR/er.json"
  printf '%s\n' "$LR" > "$BATS_FILE_TMPDIR/lr.json"
  snap base
  build_open
  snap open
  post s1 ready >/dev/null
  post s2 ready >/dev/null
  snap negotiating
  PID=$(post s1 proposal "$(proposal_file)")
  snap proposed
  post s2 accept >/dev/null
  post s1 decision >/dev/null
  post s2 decision >/dev/null
  snap decided
}

snap() {
  local dir="$BATS_FILE_TMPDIR/snap-$1"
  rm -rf "$dir"
  mkdir -p "$dir"
  cp -R "$FAKE_GLAB_DIR/." "$dir/"
  printf 'DID=%s\nPID=%s\n' "${DID:-}" "${PID:-}" > "$BATS_FILE_TMPDIR/meta-$1"
}

restore() {
  rm -rf "$FAKE_GLAB_DIR"
  mkdir -p "$FAKE_GLAB_DIR"
  cp -R "$BATS_FILE_TMPDIR/snap-$1/." "$FAKE_GLAB_DIR/"
  : > "$FAKE_GLAB_DIR/requests.log"
  : > "$FAKE_GLAB_DIR/faults.tsv"
  source "$BATS_FILE_TMPDIR/meta-$1"
  if [[ -n $DID ]]; then
    write_state s1 "$EF" user-service#1 "$LF" frontend#1 "$(thread_ref "$DID")"
    write_state s2 "$LF" frontend#1 "$EF" user-service#1 "$(thread_ref "$DID")"
  fi
}

setup() {
  decrossing_setup
  load_lib config gitlab compare intent scan lock protocol state negotiate
  export DX_REQUEST_TIMEOUT_S=5
  restore base
  lock_acquire 101-1 s1 $$ >/dev/null
  lock_acquire 102-1 s2 $$ >/dev/null
  ER=$(cat "$BATS_FILE_TMPDIR/er.json")
  LR=$(cat "$BATS_FILE_TMPDIR/lr.json")
  write_state s1 "$EF" user-service#1 "$LF" frontend#1
  write_state s2 "$LF" frontend#1 "$EF" user-service#1
}

build_open() {
  DID=$(negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR")
  write_state s1 "$EF" user-service#1 "$LF" frontend#1 "$(thread_ref "$DID")"
  write_state s2 "$LF" frontend#1 "$EF" user-service#1 "$(thread_ref "$DID")"
}

open_thread() {
  restore open
}

post() {
  negotiate_post "$1" "$2" "$(conflict_key)" "${3:-}"
}

proposal_file() {
  write_yaml proposal "strategy: contract_first
contract: PATCH roles
order: owner first
intent_changes:
  - feature: user-service#1
    add_agreed:
      - { resource: '$R1', owner: user-service#1, consumer: frontend#1 }
  - feature: frontend#1
    add_agreed:
      - { resource: '$R1', owner: user-service#1, consumer: frontend#1 }"
}

to_negotiating() {
  restore negotiating
}

to_proposed() {
  restore proposed
}

to_decided() {
  restore decided
}

@test "negotiate_open_thread creates one valid thread and returns its discussion id" {
  run negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR"
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  local did=$output
  [ "$(thread_state)" = open ]
  [ "$(jq -r .discussion_id <<<"$(own_thread)")" = "$did" ]
  [ "$(thread_count)" -eq 1 ]
}

@test "negotiate_open_thread called again reuses the thread and writes nothing" {
  local first
  first=$(negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR")
  : > "$FAKE_GLAB_DIR/requests.log"
  run negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR"
  [ "$output" = "$first" ]
  ! fl_requests | grep -q '^POST'
}

@test "negotiate_open_thread from the Late lock owner makes the same thread" {
  local a b
  a=$(negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR")
  b=$(negotiate_open_thread s2 "$(entry_json)" "$ER" "$LR")
  [ "$a" = "$b" ]
  [ "$(thread_count)" -eq 1 ]
}

@test "AT-02 simultaneous publish: a stale read creates a second thread, both sides end on the lowest first note id" {
  local first
  first=$(negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR")
  scan_threads_real=$(declare -f scan_threads)
  eval "${scan_threads_real/scan_threads/scan_threads_orig}"
  scan_threads() {
    if [[ ! -f $BATS_TEST_TMPDIR/stale-done ]]; then
      : > "$BATS_TEST_TMPDIR/stale-done"
      printf '[]\n'
    else
      scan_threads_orig "$@"
    fi
  }
  run negotiate_open_thread s2 "$(entry_json)" "$ER" "$LR"
  [ "$status" -eq 0 ]
  [ "$output" = "$first" ]
  [ "$(thread_count)" -eq 2 ]
  scan_threads() { scan_threads_orig "$@"; }
  run negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR"
  [ "$output" = "$first" ]
}

@test "negotiate_open_thread without a lock is exit 4 and writes nothing" {
  run --separate-stderr negotiate_open_thread s3 "$(entry_json)" "$ER" "$LR"
  [ "$status" -eq 4 ]
  [ "$(thread_count)" -eq 0 ]
}

@test "negotiate_open_thread fails with 5 when GitLab is unreachable" {
  fl_fault GET 'projects/101/issues/1/discussions' offline
  run --separate-stderr negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR"
  [ "$status" -eq 5 ]
}

@test "negotiate_notify posts a Notify on the Late issue that protocol_notify_ok accepts" {
  open_thread
  run negotiate_notify s2 "$(entry_json)" "$(thread_ref "$DID")"
  [ "$status" -eq 0 ]
  local notes
  notes=$(gitlab_notes 102 1)
  protocol_notify_ok "$notes" "$(conflict_key)" "$(thread_ref "$DID")" "$(ctx_now)"
}

@test "negotiate_notify without a lock is exit 4" {
  open_thread
  run --separate-stderr negotiate_notify s3 "$(entry_json)" "$(thread_ref "$DID")"
  [ "$status" -eq 4 ]
  [ "$(gitlab_notes 102 1 | jq '[.[] | select(.body | startswith("<!-- decross:notify"))] | length')" -eq 0 ]
}

@test "AT-24 negotiate_signal creates the missing thread and the missing Notify, once" {
  run negotiate_signal s2 "$LR" "$(entry_json)" "$(ctx_now)"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.thread.discussion_id != null' <<<"$output")" = true ]
  local entry=$output
  [ "$(thread_count)" -eq 1 ]
  protocol_notify_ok "$(gitlab_notes 102 1)" "$(conflict_key)" "$(jq -c .thread <<<"$entry")" "$(ctx_now)"
  : > "$FAKE_GLAB_DIR/requests.log"
  run negotiate_signal s2 "$LR" "$entry" "$(ctx_now)"
  [ "$status" -eq 0 ]
  ! fl_requests | grep -q '^POST'
}

@test "negotiate_signal writes a new Notify when the last one points to another thread" {
  open_thread
  negotiate_notify s2 "$(entry_json)" "$(thread_ref other)" >/dev/null
  run negotiate_signal s2 "$LR" "$(jq -c --argjson t "$(thread_ref "$DID")" '.thread = $t' <<<"$(entry_json)")" "$(ctx_now)"
  [ "$status" -eq 0 ]
  protocol_notify_ok "$(gitlab_notes 102 1)" "$(conflict_key)" "$(thread_ref "$DID")" "$(ctx_now)"
}

@test "negotiate_signal without the lock of the own feature is exit 4" {
  run --separate-stderr negotiate_signal s1 "$LR" "$(entry_json)" "$(ctx_now)"
  [ "$status" -eq 4 ]
}

@test "negotiate_post walks the AI path: ready, ready, proposal, accept, two Decisions" {
  open_thread
  run post s1 ready
  [ "$status" -eq 0 ]
  [ "$(thread_state)" = open ]
  post s2 ready >/dev/null
  [ "$(thread_state)" = negotiating ]
  PID=$(post s1 proposal "$(proposal_file)")
  [ "$(thread_state)" = proposed ]
  post s2 accept >/dev/null
  [ "$(thread_state)" = accepted ]
  post s1 decision >/dev/null
  [ "$(thread_state)" = accepted ]
  post s2 decision >/dev/null
  [ "$(thread_state)" = decided ]
  [ "$(jq -r .proposal_note_id <<<"$(own_thread)")" = "$PID" ]
}

@test "negotiate_post refuses an invalid transition with exit 3 and writes nothing" {
  open_thread
  : > "$FAKE_GLAB_DIR/requests.log"
  run --separate-stderr post s2 accept
  [ "$status" -eq 3 ]
  ! fl_requests | grep -q '^POST'
  run --separate-stderr post s1 proposal "$(proposal_file)"
  [ "$status" -eq 3 ]
}

@test "negotiate_post with invalid content is exit 2" {
  to_negotiating
  run --separate-stderr post s1 proposal "$(write_yaml bad 'strategy: nope')"
  [ "$status" -eq 2 ]
  run --separate-stderr post s1 proposal "$(write_yaml bad2 'a: [unclosed')"
  [ "$status" -eq 2 ]
}

@test "negotiate_post of an unknown type or conflict id is exit 2" {
  open_thread
  run --separate-stderr negotiate_post s1 frobnicate "$(conflict_key)"
  [ "$status" -eq 2 ]
  run --separate-stderr negotiate_post s1 ready conf-000000000000
  [ "$status" -eq 2 ]
}

@test "negotiate_post without a thread is exit 3" {
  run --separate-stderr post s1 ready
  [ "$status" -eq 3 ]
}

@test "negotiate_post without the Feature lock is exit 4" {
  open_thread
  lock_release 101-1 s1
  run --separate-stderr post s1 ready
  [ "$status" -eq 4 ]
}

@test "negotiate_post refuses an Escalate that uses the reserved reason" {
  open_thread
  run --separate-stderr post s1 escalate "$(write_yaml esc 'reason: apply_conflict')"
  [ "$status" -eq 2 ]
}

@test "negotiate_post fails with 5 when GitLab is offline" {
  open_thread
  fl_fault POST 'discussions/' offline
  run --separate-stderr post s1 ready
  [ "$status" -eq 5 ]
}

@test "negotiate_post refuses an Accept when the intent changed after the Proposal" {
  to_proposed
  local f="$BATS_TEST_TMPDIR/new-intent.md"
  codec_yaml_to_json < "$REPO_ROOT/tests/fixtures/intents/user-service-1.yaml" | jq -c '.services["user-service"].endpoints.owns += ["GET /api/v1/other"]' | codec_note_build intent > "$f"
  fl_tick 5
  fl_edit_note 101 1 "$(jq -r .note_id <<<"$ER")" "$f" >/dev/null
  run --separate-stderr post s2 accept
  [ "$status" -eq 3 ]
}

@test "AT-04a a resolved thread keeps working: updated_at changes, messages stay valid" {
  to_proposed
  fl_resolve 101 1 "$DID" >/dev/null
  [ "$(thread_state)" = proposed ]
  run post s2 accept
  [ "$status" -eq 0 ]
  [ "$(thread_state)" = accepted ]
}

@test "an edited protocol note is ignored by the next read" {
  to_negotiating
  local f="$BATS_TEST_TMPDIR/edit.md" note
  note=$(gitlab_discussion 101 1 "$DID" | jq -r '.notes[1].id')
  printf '<!-- decross:ready -->\n```yaml\nprotocol_version: 1\n```\n' > "$f"
  fl_edit_note 101 1 "$note" "$f" >/dev/null
  [ "$(thread_state)" = open ]
}

@test "AT-05 a human rejects: Accept, then Escalate; intents unchanged; Pending settle" {
  to_proposed
  post s2 accept >/dev/null
  local before
  before=$(gitlab_notes 101 1 | jq -c '[.[] | select(.id == '"$(jq -r .note_id <<<"$ER")"') | .body]')
  run post s2 escalate "$(write_yaml esc 'reason: user rejected')"
  [ "$status" -eq 0 ]
  [ "$(thread_state)" = escalated ]
  [ "$(gitlab_notes 101 1 | jq -c '[.[] | select(.id == '"$(jq -r .note_id <<<"$ER")"') | .body]')" = "$before" ]
  [ "$(protocol_pending "$(own_thread)" early '[]' '{}')" = settle ]
}

@test "manual path: Escalate, first Decision with resolution, second Decision" {
  to_proposed
  post s1 escalate "$(write_yaml esc 'reason: talk')" >/dev/null
  run post s1 decision "$(write_yaml man "resolution: we agreed on a call
intent_changes:
  - feature: frontend#1
    add_agreed:
      - { resource: '$R1', owner: user-service#1, consumer: frontend#1 }")"
  [ "$status" -eq 0 ]
  [ "$(thread_state)" = manual_proposed ]
  run post s2 decision
  [ "$status" -eq 0 ]
  [ "$(thread_state)" = decided ]
}

@test "negotiate_close posts Closed and the thread is closed afterwards" {
  to_proposed
  local entry
  entry=$(jq -c --argjson t "$(thread_ref "$DID")" '.thread = $t' <<<"$(entry_json)")
  run negotiate_close s2 "$entry"
  [ "$status" -eq 0 ]
  local d
  d=$(scan_threads "$EF")
  [ "$(protocol_find_thread "$d" "$(conflict_key)" "$EF" "$LF" "$(ctx_now)" | jq -c '.closed | length')" -eq 1 ]
}

@test "negotiate_close in decided with an operation left is refused with 3" {
  to_decided
  local entry
  entry=$(jq -c --argjson t "$(thread_ref "$DID")" '.thread = $t' <<<"$(entry_json)")
  run --separate-stderr negotiate_close s1 "$entry"
  [ "$status" -eq 3 ]
}

@test "AT-35 after Closed the same Conflict key gets a new thread" {
  to_proposed
  local entry old
  entry=$(jq -c --argjson t "$(thread_ref "$DID")" '.thread = $t' <<<"$(entry_json)")
  negotiate_close s2 "$entry" >/dev/null
  old=$DID
  local new
  new=$(negotiate_open_thread s1 "$(entry_json)" "$ER" "$LR")
  [ "$new" != "$old" ]
  [ "$(thread_state)" = open ]
}

@test "AT-19 side A applied, side B crashed: restart gives apply_decision and apply without new negotiation" {
  to_decided
  run negotiate_apply_decision s1 "$(conflict_key)"
  [ "$status" -eq 0 ]
  [ "$(tail -1 <<<"$output")" = applied ]
  [ "$(thread_state)" = decided ]
  local ctx
  ctx=$(ctx_now)
  local ops
  ops=$(intent_ops_for "$(jq -c '.proposal.intent_changes' <<<"$(own_thread)")" frontend#1)
  [ "$(intent_ops_status "$(jq -c .late <<<"$ctx")" "$ops" "user-service#1 / $DID" "$(jq -r .proposal_note_id <<<"$(own_thread)")" | jq -r '.[0].status')" = apply ]
  run negotiate_apply_decision s2 "$(conflict_key)"
  [ "$status" -eq 0 ]
  [ "$(tail -1 <<<"$output")" = applied ]
  [ "$(thread_state)" = decided ]
  [ "$(thread_count)" -eq 1 ]
}

@test "AT-34 decision apply twice: the second run is nothing_to_do and writes nothing" {
  to_decided
  negotiate_apply_decision s1 "$(conflict_key)" >/dev/null
  : > "$FAKE_GLAB_DIR/requests.log"
  run negotiate_apply_decision s1 "$(conflict_key)"
  [ "$status" -eq 0 ]
  [ "$(tail -1 <<<"$output")" = nothing_to_do ]
  ! fl_requests | grep -q '^\(POST\|PUT\)'
}

@test "negotiate_apply_decision prints the operations as the first line before any write" {
  to_decided
  run negotiate_apply_decision s1 "$(conflict_key)"
  [ "$(jq -c '.add_agreed | length' <<<"$(head -1 <<<"$output")")" -eq 1 ]
}

@test "negotiate_apply_decision writes the agreement into the intent and sets and clears publishing" {
  to_decided
  negotiate_apply_decision s1 "$(conflict_key)" >/dev/null
  local doc
  doc=$(intent_body 101 1 "$(jq -r .note_id <<<"$ER")" | codec_note_parse 65536 | jq -c .doc)
  [ "$(jq -c '.agreed | length' <<<"$doc")" -eq 1 ]
  [ "$(jq -r '.agreed[0].consumer' <<<"$doc")" = frontend#1 ]
  [ "$(jq -r '.publishing' "$DECROSSING_HOME/features/101-1.json")" = null ]
  grep -q -- '--feature user-service#1' "$BATS_TEST_TMPDIR/check_once.log"
  grep -q -- '--cwd' "$BATS_TEST_TMPDIR/check_once.log"
}

@test "negotiate_apply_decision requires the Feature lock (exit 4)" {
  to_decided
  write_state s3 "$EF" user-service#1 "$LF" frontend#1 "$(thread_ref "$DID")"
  run --separate-stderr negotiate_apply_decision s3 "$(conflict_key)"
  [ "$status" -eq 4 ]
}

@test "negotiate_apply_decision on a thread that is not decided is exit 3" {
  to_proposed
  run --separate-stderr negotiate_apply_decision s1 "$(conflict_key)"
  [ "$status" -eq 3 ]
}

@test "AT-36 an operation in conflict: Escalate apply_conflict, intent unchanged, exit 3" {
  to_negotiating
  local conflicting
  conflicting=$(write_yaml prop2 "strategy: defer
contract: x
intent_changes:
  - feature: user-service#1
    add_uses:
      - { resource: '$R1', used_by: [frontend] }")
  PID=$(post s1 proposal "$conflicting")
  post s2 accept >/dev/null
  post s1 decision >/dev/null
  post s2 decision >/dev/null
  [ "$(thread_state)" = decided ]
  local before
  before=$(intent_body 101 1 "$(jq -r .note_id <<<"$ER")")
  run negotiate_apply_decision s1 "$(conflict_key)"
  [ "$status" -eq 3 ]
  [ "$(tail -1 <<<"$output")" = escalated ]
  [ "$(intent_body 101 1 "$(jq -r .note_id <<<"$ER")")" = "$before" ]
  [ "$(thread_state)" = escalated ]
  [ "$(jq -r '.messages[-1].body.reason' <<<"$(own_thread)")" = apply_conflict ]
}

@test "cmd_msg posts through the session id and a content file" {
  open_thread
  DECROSSING_SESSION_ID=s1 run cmd_msg ready "$(conflict_key)"
  [ "$status" -eq 0 ]
  DECROSSING_SESSION_ID=s2 run cmd_msg ready "$(conflict_key)"
  [ "$status" -eq 0 ]
  DECROSSING_SESSION_ID=s1 run cmd_msg proposal "$(conflict_key)" --file "$(proposal_file)"
  [ "$status" -eq 0 ]
  [ "$(thread_state)" = proposed ]
}

@test "cmd_msg rejects missing arguments with 1" {
  run --separate-stderr cmd_msg
  [ "$status" -eq 1 ]
  run --separate-stderr cmd_msg ready
  [ "$status" -eq 1 ]
}

@test "cmd_decision_apply runs the apply" {
  to_decided
  DECROSSING_SESSION_ID=s1 run cmd_decision_apply "$(conflict_key)"
  [ "$status" -eq 0 ]
  [ "$(tail -1 <<<"$output")" = applied ]
}

write_state_both() {
  local sid=$1 did=$2 k
  k=$(conflict_key)
  jq -nc --arg s "$sid" --arg k "$k" --arg r "$R1" --argjson e "$EF" --argjson l "$LF" --argjson th "$(thread_ref "$did")" '{
    session_id: $s, features: [
      {feature: $e, ref: "user-service#1", conflicts: [{conflict_id: $k, with: $l, with_ref: "frontend#1", resources: [$r], thread: $th}]},
      {feature: $l, ref: "frontend#1", conflicts: [{conflict_id: $k, with: $e, with_ref: "user-service#1", resources: [$r], thread: $th}]}]}' | state_write "$sid"
}

@test "a session that leads both features needs --as and writes as the named side (AT-30, umbrella)" {
  open_thread
  lock_release 102-1 s2
  lock_acquire 102-1 s1 $$ >/dev/null
  write_state_both s1 "$DID"
  run --separate-stderr post s1 ready
  [ "$status" -eq 6 ]
  run --separate-stderr negotiate_post s1 ready "$(conflict_key)" "" frontend#1
  [ "$status" -eq 0 ]
  [ "$(jq -r '.messages[-1] | [.type, .side] | join(",")' <<<"$(own_thread)")" = "ready,late" ]
  run --separate-stderr negotiate_post s1 ready "$(conflict_key)" "" user-service#1
  [ "$status" -eq 0 ]
  [ "$(jq -r '.ready | [.early, .late] | join(",")' <<<"$(own_thread)")" = "true,true" ]
}

@test "cmd_msg takes --as <ref>" {
  open_thread
  lock_release 102-1 s2
  lock_acquire 102-1 s1 $$ >/dev/null
  write_state_both s1 "$DID"
  DECROSSING_SESSION_ID=s1 run --separate-stderr cmd_msg ready "$(conflict_key)" --as frontend#1
  [ "$status" -eq 0 ]
  DECROSSING_SESSION_ID=s1 run --separate-stderr cmd_msg ready "$(conflict_key)"
  [ "$status" -eq 6 ]
}

@test "negotiate_post falls back to the Known conflicts files when the state is missing" {
  open_thread
  rm -f "$DECROSSING_HOME/state/s2.json" "$DECROSSING_HOME/state/s1.json"
  mkdir -p "$DECROSSING_HOME/features"
  jq -nc --arg k "$(conflict_key)" --arg r "$R1" --argjson e "$EF" --argjson l "$LF" --argjson th "$(thread_ref "$DID")" \
    '{format: 1, feature: $l, ref: "frontend#1", conflicts: [{conflict_id: $k, with: $e, with_ref: "user-service#1", resources: [$r], thread: $th}]}' > "$DECROSSING_HOME/features/102-1.json"
  run --separate-stderr post s2 ready
  [ "$status" -eq 0 ]
  [ "$(jq -r '.ready.late' <<<"$(own_thread)")" = true ]
}

@test "a write by a GitLab user that is not the intent author is refused with 4 and writes nothing" {
  open_thread
  : > "$FAKE_GLAB_DIR/requests.log"
  FAKE_GLAB_USER=78 run --separate-stderr post s1 ready
  [ "$status" -eq 4 ]
  ! fl_requests | grep -q '^POST'
}

@test "apply decision records the check: Known conflicts merge, checked_intent, publishing cleared" {
  to_decided
  jq -nc --arg k "$(conflict_key)" --arg r "$R1" --argjson e "$EF" --argjson th "$(thread_ref "$DID")" '{
    connection: {last_full_scan_complete: true},
    features: [{feature: {project_id: 101, iid: 1}, ref: "user-service#1", branch: "1-change-user-roles", services: ["user-service"], intent_version: {note_id: 1000, updated_at: "2026-11-27T10:00:09.000Z"},
      conflicts: [{conflict_id: $k, with: {project_id: 102, iid: 1}, with_ref: "frontend#1", resources: [$r], blocked_services: ["user-service"], thread: $th, found_at: "2026-11-27T10:00:05.000Z", source: "full",
                   early: $e, late: {project_id: 102, iid: 1}}]}]}' > "$BATS_TEST_TMPDIR/check_once.out"
  run negotiate_apply_decision s1 "$(conflict_key)"
  [ "$status" -eq 0 ]
  local known="$DECROSSING_HOME/features/101-1.json"
  [ "$(jq -r '[.publishing, .checked_intent.note_id, (.last_success_check_at != null), .branch, (.conflicts | length)] | map(tostring) | join(",")' "$known")" = "null,1000,true,1-change-user-roles,1" ]
}

@test "apply decision clears publishing when the intent write fails" {
  to_decided
  fl_fault PUT 'projects/101/issues/1/notes' 503
  run --separate-stderr negotiate_apply_decision s1 "$(conflict_key)"
  [ "$status" -eq 5 ]
  [ "$(jq -r '.publishing' "$DECROSSING_HOME/features/101-1.json")" = null ]
}

@test "apply decision signals a new Conflict without a thread" {
  to_decided
  jq -nc --arg k "conf-aaaaaaaaaaaa" --arg r "$R1" '{
    connection: {last_full_scan_complete: true},
    features: [{feature: {project_id: 101, iid: 1}, ref: "user-service#1", branch: "b", services: [], intent_version: {note_id: 1000, updated_at: "x"},
      conflicts: [{conflict_id: $k, with: {project_id: 102, iid: 1}, with_ref: "frontend#1", resources: [$r], blocked_services: [], thread: null, found_at: "t", source: "full",
                   early: {project_id: 101, iid: 1}, late: {project_id: 102, iid: 1}}]}]}' > "$BATS_TEST_TMPDIR/check_once.out"
  negotiate_apply_decision s1 "$(conflict_key)" >/dev/null
  [ "$(thread_count)" -eq 2 ]
}

@test "negotiate_post falls back to the Known conflicts files when the state has no such conflict" {
  open_thread
  jq -nc '{session_id: "s2", features: [{feature: {project_id: 102, iid: 1}, ref: "frontend#1", conflicts: []}]}' | state_write s2
  mkdir -p "$DECROSSING_HOME/features"
  jq -nc --arg k "$(conflict_key)" --arg r "$R1" --argjson e "$EF" --argjson l "$LF" --argjson th "$(thread_ref "$DID")" \
    '{format: 1, feature: $l, ref: "frontend#1", conflicts: [{conflict_id: $k, with: $e, with_ref: "user-service#1", resources: [$r], thread: $th}]}' > "$DECROSSING_HOME/features/102-1.json"
  run --separate-stderr post s2 ready
  [ "$status" -eq 0 ]
}
