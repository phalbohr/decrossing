load '../helpers/common'
load '../fixtures/protocol/helpers'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  load_lib compare protocol
  reset_notes
  CTX=$(mk_ctx)
}

to_proposed() {
  start
  ready_both
  propose 1 "$CTX"
}

to_accepted() {
  to_proposed
  accept_late 3003
}

to_decided() {
  to_accepted
  decision_ai early 77 3003
  decision_ai late 78 3003
}

@test "replay fails with 2 when the first note is not a valid conflict" {
  add 77 decross:ready "$(mk_doc early)"
  run_replay "$CTX"
  [ "$status" -eq 2 ]
}

@test "replay fails with 2 when the first note has the wrong author" {
  add 99 decross:conflict "$(conflict_doc)"
  run_replay "$CTX"
  [ "$status" -eq 2 ]
}

@test "replay fails with 2 on an empty discussion" {
  run --separate-stderr protocol_replay '{"id":"d1","notes":[]}' "$CTX"
  [ "$status" -eq 2 ]
}

@test "a new thread is open with nobody ready" {
  start
  run_replay "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '[.state, .round, .counters, .first_note_id, .discussion_id] | join(",")')" = "open,0,0,3000,d1" ]
  [ "$(jqr '.ready | [.early, .late] | join(",")')" = "false,false" ]
}

@test "one ready keeps the thread open, two ready start negotiating" {
  start
  add 77 decross:ready "$(mk_doc early)"
  run_replay "$CTX"
  [ "$(jqr '.state')" = open ]
  [ "$(jqr '.ready.early')" = true ]
  add 78 decross:ready "$(mk_doc late)"
  run_replay "$CTX"
  [ "$(jqr '.state')" = negotiating ]
}

@test "proposal round 1 from the Early side moves to proposed" {
  to_proposed
  run_replay "$CTX"
  [ "$(jqr '[.state, .round, .proposal_note_id] | join(",")')" = "proposed,1,3003" ]
  [ "$(jqr '.last_message_side')" = early ]
}

@test "proposal from the Late side is an invalid transition" {
  start
  ready_both
  add 78 "decross:proposal round=1" "$(mk_doc late "$(jq -nc --argjson b "$(based_on "$CTX")" --arg c "$R1" '{round: 1, based_on: $b, conflict: [$c], strategy: "defer", contract: "x", intent_changes: []}')")"
  run_replay "$CTX"
  [ "$(jqr '.state')" = negotiating ]
  [ "$(jqr '.ignored[0].reason')" = invalid_transition ]
}

@test "proposal with a wrong round number is an invalid transition" {
  start
  ready_both
  propose 2 "$CTX"
  run_replay "$CTX"
  [ "$(jqr '.state')" = negotiating ]
  [ "$(jqr '.ignored[0].reason')" = invalid_transition ]
}

@test "accept moves to accepted; both Decisions move to decided" {
  to_accepted
  run_replay "$CTX"
  [ "$(jqr '.state')" = accepted ]
  decision_ai early 77 3003
  run_replay "$CTX"
  [ "$(jqr '.state')" = accepted ]
  [ "$(jqr '.decisions.early != null and .decisions.late == null')" = true ]
  decision_ai late 78 3003
  run_replay "$CTX"
  [ "$(jqr '.state')" = decided ]
}

@test "accept from the Early side is an invalid transition" {
  to_proposed
  add 77 decross:accept "$(mk_doc early '{"in_reply_to": 3003}')"
  run_replay "$CTX"
  [ "$(jqr '.state')" = proposed ]
  [ "$(jqr '.ignored[0].reason')" = invalid_transition ]
}

@test "accept that answers another note is an invalid transition" {
  to_proposed
  accept_late 2999
  run_replay "$CTX"
  [ "$(jqr '.state')" = proposed ]
  [ "$(jqr '.ignored[0].reason')" = invalid_transition ]
}

@test "counter and counter limit: a third round is refused after two counters" {
  to_proposed
  counter_late 1 3003
  run_replay "$CTX"
  [ "$(jqr '[.state, .counters] | join(",")')" = "countered,1" ]
  propose 2 "$CTX"
  counter_late 2 "$(( $(next_id) - 1 ))"
  run_replay "$CTX"
  [ "$(jqr '[.state, .counters, .round] | join(",")')" = "countered,2,2" ]
  propose 3 "$CTX"
  run_replay "$CTX"
  [ "$(jqr '.state')" = countered ]
  [ "$(jqr '.ignored[-1].reason')" = invalid_transition ]
  escalate_by early 77
  run_replay "$CTX"
  [ "$(jqr '.state')" = escalated ]
}

@test "counter with a wrong round or in_reply_to is an invalid transition" {
  to_proposed
  counter_late 2 3003
  counter_late 1 9999
  run_replay "$CTX"
  [ "$(jqr '.state')" = proposed ]
  [ "$(jqr '[.ignored[].reason] | unique | join(",")')" = invalid_transition ]
}

@test "AT-20 stale proposal: an accept after an intent change is stale and the state goes back to negotiating" {
  to_proposed
  accept_late 3003
  local stale
  stale=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 13)")")
  run_replay "$stale"
  [ "$(jqr '.state')" = negotiating ]
  [ "$(jqr '.ignored[0].reason')" = invalid_transition ]
  [ "$(jqr '.round')" -eq 1 ]
  [ "$(jqr '.decisions | [.early, .late] | map(. == null) | all')" = true ]
}

@test "AT-20 a change after the accept keeps the accept valid but the open proposal goes back to negotiating" {
  to_proposed
  accept_late 3003
  local later
  later=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 100)")")
  run_replay "$later"
  [ "$(jqr '.ignored | length')" -eq 0 ]
  [ "$(jqr '.state')" = negotiating ]
  [ "$(jqr '.messages | map(.type) | join(",")')" = "conflict,ready,ready,proposal,accept" ]
}

@test "a new intent note (other note id) counts as changed at its created_at" {
  to_proposed
  accept_late 3003
  local replaced
  replaced=$(mk_ctx "$(mk_record user-service#1 "$EF" 2500 77 "$(at 14)")")
  run_replay "$replaced"
  [ "$(jqr '.ignored[0].reason')" = invalid_transition ]
}

@test "a side without an intent record makes the proposal stale" {
  to_proposed
  accept_late 3003
  local none
  none=$(jq -c '.early = null' <<<"$CTX")
  run --separate-stderr protocol_replay "$(mk_disc d1 "${NOTES[@]}")" "$none"
  [ "$status" -eq 2 ]
}

@test "RV-01 one side applies after both Decisions: replay stays decided, the other side keeps apply_decision" {
  to_decided
  local applied
  applied=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 100)")")
  set_ops user-service#1 '[{"op":"add_agreed","resource":"r","status":"done"}]'
  set_ops frontend#1 '[{"op":"add_agreed","resource":"r","status":"apply"}]'
  run_replay "$applied"
  [ "$(jqr '.state')" = decided ]
  local thread=$output
  run protocol_pending "$thread" early '[{"op":"add_agreed","status":"done"}]' "$(jq -c '.config' <<<"$applied")"
  [ "$output" = none ]
  run protocol_pending "$thread" late '[{"op":"add_agreed","status":"apply"}]' "$(jq -c '.config' <<<"$applied")"
  [ "$output" = apply_decision ]
}

@test "RV-02 Closed in decided with an operation not done is invalid" {
  to_decided
  set_ops frontend#1 '[{"op":"add_agreed","resource":"r","status":"apply"}]'
  closed_by early 77
  run_replay "$CTX"
  [ "$(jqr '.state')" = decided ]
  [ "$(jqr '.ignored[0].reason')" = invalid_transition ]
}

@test "Closed in decided is valid when every operation of both sides is done" {
  to_decided
  set_ops user-service#1 '[{"op":"add_agreed","resource":"r","status":"done"}]'
  set_ops frontend#1 '[{"op":"add_agreed","resource":"r","status":"done"}]'
  closed_by early 77
  run_replay "$CTX"
  [ "$(jqr '.state')" = closed ]
}

@test "Closed in decided with no operations at all is valid" {
  to_decided
  closed_by late 78
  run_replay "$CTX"
  [ "$(jqr '.state')" = closed ]
}

@test "Closed before decided is accepted without any check" {
  to_proposed
  closed_by late 78
  run_replay "$CTX"
  [ "$(jqr '.state')" = closed ]
}

@test "any message after Closed is invalid with after_closed" {
  to_proposed
  closed_by late 78
  accept_late 3003
  escalate_by early 77
  closed_by early 77
  run_replay "$CTX"
  [ "$(jqr '.state')" = closed ]
  [ "$(jqr '[.ignored[].reason] | unique | join(",")')" = after_closed ]
  [ "$(jqr '.ignored | length')" -eq 3 ]
}

@test "a note from another author than the intent author is ignored" {
  start
  add 99 decross:ready "$(mk_doc early)"
  add 77 decross:ready "$(mk_doc late)"
  run_replay "$CTX"
  [ "$(jqr '.ready.early')" = false ]
  [ "$(jqr '.ignored | map(.reason) | join(",")')" = "author_not_intent_author,author_not_intent_author" ]
}

@test "AT-30 one author for two features: sides come from sender" {
  local same
  same=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)")" "$(mk_record frontend#1 "$LF" 2001 77 "$(at 1)")")
  start
  add 77 decross:ready "$(mk_doc early)"
  add 77 decross:ready "$(mk_doc late)"
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$same")"
  add 77 decross:accept "$(mk_doc late '{"in_reply_to": 3003}')"
  run_replay "$same"
  [ "$(jqr '.state')" = accepted ]
  [ "$(jqr '.messages | map(.side) | join(",")')" = "early,early,late,early,late" ]
}

@test "an edited note is ignored with reason edited" {
  start
  add 77 decross:ready "$(mk_doc early)" '"2026-11-27T10:05:00Z"'
  run_replay "$CTX"
  [ "$(jqr '.ready.early')" = false ]
  [ "$(jqr '.ignored[0].reason')" = edited ]
}

@test "AT-04a resolving a thread changes updated_at but the messages stay valid" {
  start
  ready_both
  local i
  for i in 1 2; do
    NOTES[i]=$(jq -c '.updated_at = "2026-11-27T11:00:00.000Z"' <<<"${NOTES[i]}")
  done
  run_replay "$CTX"
  [ "$(jqr '.state')" = negotiating ]
  [ "$(jqr '.ignored | length')" -eq 0 ]
}

@test "a protocol note without last_edited_by fails the read with 3" {
  start
  NOTES+=("$(mk_note 3001 77 11 decross:ready "$(mk_doc early)" | jq -c 'del(.last_edited_by)')")
  run_replay "$CTX"
  [ "$status" -eq 3 ]
}

@test "a note that is not a decrossing note is skipped silently" {
  start
  NOTES+=('{"id":3001,"body":"hello","author":{"id":77},"created_at":"2026-11-27T10:00:11.000Z","system":false}')
  ready_both
  run_replay "$CTX"
  [ "$(jqr '.ignored | length')" -eq 0 ]
  [ "$(jqr '.messages | length')" -eq 3 ]
}

@test "system notes are skipped" {
  start
  NOTES+=('{"id":3001,"body":"<!-- decross:ready -->","author":{"id":77},"created_at":"2026-11-27T10:00:11.000Z","system":true}')
  run_replay "$CTX"
  [ "$(jqr '.ignored | length')" -eq 0 ]
  [ "$(jqr '.ready.early')" = false ]
}

@test "wrong conflict id and sender outside the pair are ignored with their reasons" {
  start
  add 77 decross:ready "$(mk_doc early | jq -c '.conflict_id = "conf-000000000000"')"
  add 77 decross:ready "$(mk_doc early | jq -c '.sender = {"project_id": 999, "iid": 9}')"
  run_replay "$CTX"
  [ "$(jqr '.ignored | map(.reason) | join(",")')" = "wrong_conflict_id,sender_not_in_pair" ]
}

@test "schema errors are invalid_schema" {
  start
  add 77 decross:ready "$(mk_doc early | jq -c '.protocol_version = 2')"
  add 77 decross:ready "$(mk_doc early | jq -c '.conflict_id = "bad"')"
  add 77 decross:ready "$(mk_doc early | jq -c 'del(.sender)')"
  ready_both
  propose 1 "$CTX"
  add 78 decross:accept "$(mk_doc late '{"in_reply_to": "x"}')"
  run_replay "$CTX"
  [ "$(jqr '.ignored | map(.reason) | unique | join(",")')" = invalid_schema ]
  [ "$(jqr '.ignored | length')" -eq 4 ]
  [ "$(jqr '.state')" = proposed ]
}

@test "proposal with an unknown strategy or without based_on is invalid_schema" {
  start
  ready_both
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$CTX" | jq -c '.strategy = "magic"')"
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$CTX" | jq -c 'del(.based_on)')"
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$CTX" | jq -c '.round = 5')"
  run_replay "$CTX"
  [ "$(jqr '.ignored | map(.reason) | join(",")')" = "invalid_schema,invalid_schema,invalid_schema" ]
  [ "$(jqr '.state')" = negotiating ]
}

@test "a body above message_max_bytes is too_large" {
  start
  ready_both
  propose 1 "$CTX"
  local small
  small=$(jq -c '.config.message_max_bytes = 600' <<<"$CTX")
  run_replay "$small"
  [ "$status" -eq 0 ]
  [ "$(jqr '.ignored[0].reason')" = too_large ]
  [ "$(jqr '.state')" = negotiating ]
}

@test "broken YAML in a decrossing note is invalid_yaml" {
  start
  NOTES+=("$(jq -nc '{id: 3001, body: "<!-- decross:ready -->\n```yaml\nfoo: [x\n```", author: {id: 77}, created_at: "2026-11-27T10:00:11.000Z", last_edited_at: null, system: false}')")
  run_replay "$CTX"
  [ "$(jqr '.ignored[0].reason')" = invalid_yaml ]
}

@test "unknown fields are dropped from the stored body" {
  start
  add 77 decross:ready "$(mk_doc early '{"extra": "x", "other": 1}')"
  run_replay "$CTX"
  [ "$(jqr '.messages[1].body | keys | join(",")')" = "conflict_id,protocol_version,sender" ]
}

@test "AT-05 a human rejects after Accept: escalate gives escalated and Pending settle" {
  to_accepted
  escalate_by late 78
  run_replay "$CTX"
  [ "$(jqr '.state')" = escalated ]
  [ "$(jqr '.escalated')" = true ]
  [ "$(jqr '.decisions | [.early, .late] | map(. == null) | all')" = true ]
  local thread=$output
  run protocol_pending "$thread" early '[]' "$(jq -c .config <<<"$CTX")"
  [ "$output" = settle ]
  run protocol_pending "$thread" late '[]' "$(jq -c .config <<<"$CTX")"
  [ "$output" = settle ]
}

@test "after escalated, ready proposal counter and accept are invalid" {
  start
  escalate_by early 77
  add 77 decross:ready "$(mk_doc early)"
  propose 1 "$CTX"
  accept_late 3002
  counter_late 1 3002
  run_replay "$CTX"
  [ "$(jqr '.state')" = escalated ]
  [ "$(jqr '.ignored | map(.reason) | unique | join(",")')" = invalid_transition ]
  [ "$(jqr '.ignored | length')" -eq 4 ]
}

@test "escalate in escalated is a valid no-op" {
  to_proposed
  escalate_by early 77
  escalate_by late 78
  run_replay "$CTX"
  [ "$(jqr '.state')" = escalated ]
  [ "$(jqr '.ignored | length')" -eq 0 ]
}

@test "manual path from escalated: first Decision, second Decision from the other side" {
  to_proposed
  escalate_by early 77
  manual_first early 77 "$CTX"
  local first=$(( $(next_id) - 1 ))
  run_replay "$CTX"
  [ "$(jqr '[.state, .proposal_note_id] | join(",")')" = "manual_proposed,$first" ]
  [ "$(jqr '.decisions.early')" -eq "$first" ]
  decision_ai late 78 "$first"
  run_replay "$CTX"
  [ "$(jqr '.state')" = decided ]
  [ "$(jqr '.decisions.late != null')" = true ]
}

@test "manual path from open: the first Decision works and a later ready is invalid" {
  start
  manual_first late 78 "$CTX"
  add 77 decross:ready "$(mk_doc early)"
  run_replay "$CTX"
  [ "$(jqr '.state')" = manual_proposed ]
  [ "$(jqr '.ignored[0].reason')" = invalid_transition ]
}

@test "manual second Decision from the author side or with a wrong reference is invalid" {
  start
  manual_first early 77 "$CTX"
  local first=$(( $(next_id) - 1 ))
  decision_ai early 77 "$first"
  decision_ai late 78 9999
  run_replay "$CTX"
  [ "$(jqr '.state')" = manual_proposed ]
  [ "$(jqr '.ignored | map(.reason) | join(",")')" = "invalid_transition,invalid_transition" ]
}

@test "escalate in manual_proposed clears the proposal and the Decisions" {
  start
  manual_first early 77 "$CTX"
  escalate_by late 78
  run_replay "$CTX"
  [ "$(jqr '.state')" = escalated ]
  [ "$(jqr '.proposal_note_id')" = null ]
  [ "$(jqr '.decisions | [.early, .late] | map(. == null) | all')" = true ]
}

@test "a manual Decision made stale by an intent change goes back to open, or to escalated when it was escalated" {
  start
  manual_first early 77 "$CTX"
  local changed
  changed=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 100)")")
  run_replay "$changed"
  [ "$(jqr '.state')" = open ]
  [ "$(jqr '.proposal_note_id')" = null ]
  reset_notes
  start
  escalate_by early 77
  manual_first early 77 "$CTX"
  run_replay "$changed"
  [ "$(jqr '.state')" = escalated ]
}

@test "in decided only Escalate with apply_conflict is valid" {
  to_decided
  propose 2 "$CTX"
  escalate_by early 77 other_reason
  counter_late 1 3003
  run_replay "$CTX"
  [ "$(jqr '.state')" = decided ]
  [ "$(jqr '.ignored | length')" -eq 3 ]
  escalate_by early 77 apply_conflict
  run_replay "$CTX"
  [ "$(jqr '.state')" = escalated ]
  [ "$(jqr '.proposal_note_id')" = null ]
}

@test "duplicate valid messages are no-ops" {
  to_accepted
  accept_late 3003
  run_replay "$CTX"
  [ "$(jqr '.state')" = accepted ]
  [ "$(jqr '.ignored | length')" -eq 0 ]
  decision_ai early 77 3003
  decision_ai early 77 3003
  run_replay "$CTX"
  [ "$(jqr '.state')" = accepted ]
  [ "$(jqr '.ignored | length')" -eq 0 ]
}

@test "a duplicate ready is valid" {
  start
  add 77 decross:ready "$(mk_doc early)"
  add 77 decross:ready "$(mk_doc early)"
  run_replay "$CTX"
  [ "$(jqr '.ignored | length')" -eq 0 ]
  [ "$(jqr '.state')" = open ]
}

@test "an Escalate after a new manual start is not swallowed as a duplicate" {
  to_proposed
  escalate_by early 77
  manual_first early 77 "$CTX"
  escalate_by early 77
  run_replay "$CTX"
  [ "$(jqr '.state')" = escalated ]
}

@test "a later conflict or notify note inside a thread is an invalid transition" {
  start
  add 77 decross:conflict "$(conflict_doc)"
  add 77 decross:notify "$(mk_doc early "$(jq -nc --argjson t '{"project_id":101,"iid":1,"discussion_id":"d1"}' '{thread: $t}')")"
  run_replay "$CTX"
  [ "$(jqr '.ignored | map(.reason) | join(",")')" = "invalid_transition,invalid_transition" ]
}

@test "protocol_note_edited: edited, not edited, missing field" {
  run protocol_note_edited '{"last_edited_by":"dev-a"}'
  [ "$status" -eq 0 ]
  run protocol_note_edited '{"last_edited_by":null}'
  [ "$status" -eq 1 ]
  run protocol_note_edited '{"id":1}'
  [ "$status" -eq 2 ]
}

@test "protocol_valid_at: unchanged, changed later, changed earlier, no record" {
  local prop
  prop=$(jq -c '.messages[] | select(.type == "proposal") | .body' < <(to_proposed; protocol_replay "$(mk_disc d1 "${NOTES[@]}")" "$CTX"))
  run protocol_valid_at "$prop" "$(at 20)" "$CTX"
  [ "$status" -eq 0 ]
  local later earlier
  later=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 30)")")
  earlier=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 10)")")
  run protocol_valid_at "$prop" "$(at 20)" "$later"
  [ "$status" -eq 0 ]
  run protocol_valid_at "$prop" "$(at 20)" "$earlier"
  [ "$status" -eq 1 ]
  run protocol_valid_at "$prop" "$(at 20)" "$(jq -c '.late = null' <<<"$CTX")"
  [ "$status" -eq 1 ]
}

@test "protocol_valid_at treats times with and without milliseconds alike" {
  local prop
  prop=$(jq -nc --argjson b "$(based_on "$CTX" | jq -c 'map(.updated_at |= sub("\\.000Z"; "Z"))')" '{based_on: $b}')
  run protocol_valid_at "$prop" "2026-11-27T10:00:20Z" "$CTX"
  [ "$status" -eq 0 ]
}

@test "protocol_validate_note on a first note and on a note against a thread" {
  local note
  note=$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")
  run protocol_validate_note "$note" null "$CTX"
  [ "$(jqr '[.valid, .type, .side] | join(",")')" = "true,conflict,early" ]
  start
  run_replay "$CTX"
  local thread=$output
  run protocol_validate_note "$(mk_note 3001 78 11 decross:accept "$(mk_doc late '{"in_reply_to": 1}')")" "$thread" "$CTX"
  [ "$(jqr '[.valid, .reason] | join(",")')" = "false,invalid_transition" ]
  run protocol_validate_note "$(mk_note 3001 99 11 decross:ready "$(mk_doc late)")" "$thread" "$CTX"
  [ "$(jqr '.reason')" = author_not_intent_author ]
}

@test "protocol_validate_note returns not_decross for a plain note" {
  run protocol_validate_note '{"id":1,"body":"hi","author":{"id":1},"created_at":"2026-11-27T10:00:00.000Z"}' null "$CTX"
  [ "$(jqr '.reason')" = not_decross ]
}

discussions_with() {
  jq -sc '.' <<<"$(printf '%s\n' "$@")"
}

@test "AT-02 two threads for one key: the lowest first note id is the valid thread" {
  local d1 d2
  d1=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")")
  d2=$(mk_disc d2 "$(mk_note 2990 77 9 decross:conflict "$(conflict_doc)")")
  run protocol_find_thread "$(discussions_with "$d1" "$d2")" "$CONF" "$EF" "$LF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '.thread.discussion_id')" = d2 ]
  [ "$(jqr '.ignored | join(",")')" = d1 ]
  [ "$(jqr '.closed | length')" -eq 0 ]
}

@test "AT-35 a closed thread is not reused: the new thread is the valid one" {
  reset_notes
  to_decided
  closed_by early 77
  local old new
  old=$(mk_disc d1 "${NOTES[@]}")
  new=$(mk_disc d2 "$(mk_note 3500 78 500 decross:conflict "$(conflict_doc | jq -c '.sender = {"project_id":102,"iid":1}')")")
  run protocol_find_thread "$(discussions_with "$old" "$new")" "$CONF" "$EF" "$LF" "$CTX"
  [ "$(jqr '.closed | join(",")')" = d1 ]
  [ "$(jqr '.thread.discussion_id')" = d2 ]
  [ "$(jqr '.thread.state')" = open ]
}

@test "AT-04 Accept and Decision of a closed thread do not count in the new thread" {
  reset_notes
  to_decided
  closed_by early 77
  local old new
  old=$(mk_disc d1 "${NOTES[@]}")
  new=$(mk_disc d2 "$(mk_note 3500 77 500 decross:conflict "$(conflict_doc)")")
  run protocol_find_thread "$(discussions_with "$old" "$new")" "$CONF" "$EF" "$LF" "$CTX"
  [ "$(jqr '.thread.decisions | [.early, .late] | map(. == null) | all')" = true ]
  [ "$(jqr '.thread.state')" = open ]
}

@test "protocol_find_thread skips other keys, other pairs, invalid first notes and individual notes" {
  local other key bad ind
  other=$(mk_disc dk "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc | jq -c '.conflict_id = "conf-111111111111"')")")
  key=$(mk_disc dp "$(mk_note 3001 77 10 decross:conflict "$(conflict_doc | jq -c '.late = {"project_id":103,"iid":9}')")")
  bad=$(mk_disc db "$(mk_note 3002 99 10 decross:conflict "$(conflict_doc)")")
  ind='{"id":"di","individual_note":true,"notes":[]}'
  run protocol_find_thread "$(discussions_with "$other" "$key" "$bad" "$ind")" "$CONF" "$EF" "$LF" "$CTX"
  [ "$(jqr '.thread')" = null ]
  [ "$(jqr '.ignored | length')" -eq 0 ]
}

@test "protocol_find_thread on no discussions" {
  run protocol_find_thread '[]' "$CONF" "$EF" "$LF" "$CTX"
  [ "$output" = '{"thread":null,"closed":[],"ignored":[]}' ]
}

notify_note() {
  local id=$1 author=$2 sender=$3 disc=$4 conflict=${5:-$CONF}
  mk_note "$id" "$author" 40 decross:notify "$(jq -nc --arg k "$conflict" --argjson s "$sender" --arg d "$disc" '{protocol_version: 1, conflict_id: $k, sender: $s, thread: {project_id: 101, iid: 1, discussion_id: $d}}')"
}

@test "protocol_notify_ok: missing Notify" {
  run protocol_notify_ok '[]' "$CONF" '{"project_id":101,"iid":1,"discussion_id":"d1"}' "$CTX"
  [ "$status" -eq 1 ]
}

@test "protocol_notify_ok: a valid Notify to the thread" {
  run protocol_notify_ok "[$(notify_note 4000 78 "$LF" d1)]" "$CONF" '{"project_id":101,"iid":1,"discussion_id":"d1"}' "$CTX"
  [ "$status" -eq 0 ]
  run protocol_notify_ok "[$(notify_note 4000 77 "$EF" d1)]" "$CONF" '{"project_id":101,"iid":1,"discussion_id":"d1"}' "$CTX"
  [ "$status" -eq 0 ]
}

@test "protocol_notify_ok: a Notify that points elsewhere is not ok, a newer correct one is" {
  local thread='{"project_id":101,"iid":1,"discussion_id":"d2"}'
  run protocol_notify_ok "[$(notify_note 4000 78 "$LF" d1)]" "$CONF" "$thread" "$CTX"
  [ "$status" -eq 1 ]
  run protocol_notify_ok "[$(notify_note 4000 78 "$LF" d1),$(notify_note 4001 78 "$LF" d2)]" "$CONF" "$thread" "$CTX"
  [ "$status" -eq 0 ]
  run protocol_notify_ok "[$(notify_note 4000 78 "$LF" d2),$(notify_note 4001 78 "$LF" d1)]" "$CONF" "$thread" "$CTX"
  [ "$status" -eq 1 ]
}

@test "protocol_notify_ok ignores a foreign author, a wrong key, a sender outside the pair and plain notes" {
  local thread='{"project_id":101,"iid":1,"discussion_id":"d1"}'
  run protocol_notify_ok "[$(notify_note 4000 99 "$LF" d1)]" "$CONF" "$thread" "$CTX"
  [ "$status" -eq 1 ]
  run protocol_notify_ok "[$(notify_note 4000 78 "$LF" d1 conf-000000000000)]" "$CONF" "$thread" "$CTX"
  [ "$status" -eq 1 ]
  run protocol_notify_ok "[$(notify_note 4000 78 '{"project_id":9,"iid":9}' d1)]" "$CONF" "$thread" "$CTX"
  [ "$status" -eq 1 ]
  run protocol_notify_ok '[{"id":1,"body":"hi","author":{"id":78}}]' "$CONF" "$thread" "$CTX"
  [ "$status" -eq 1 ]
}

pending_of() {
  local state=$1 side=$2 extra=${3:-'{}'} ops=${4:-'[]'}
  protocol_pending "$(jq -nc --arg s "$state" --argjson x "$extra" '{state: $s, ready: {early: false, late: false}, counters: 0, decisions: {early: null, late: null}} + $x')" "$side" "$ops" '{"max_counter_rounds":2}'
}

@test "protocol_pending covers the table of negotiation.md section 8" {
  [ "$(pending_of open early)" = choose ]
  [ "$(pending_of open early '{"ready":{"early":true,"late":false}}')" = wait ]
  [ "$(pending_of negotiating early)" = propose ]
  [ "$(pending_of negotiating late)" = wait ]
  [ "$(pending_of proposed late)" = reply ]
  [ "$(pending_of proposed early)" = wait ]
  [ "$(pending_of countered early)" = propose ]
  [ "$(pending_of countered late)" = wait ]
  [ "$(pending_of accepted early)" = confirm ]
  [ "$(pending_of accepted early '{"decisions":{"early":5,"late":null}}')" = wait ]
  [ "$(pending_of escalated late)" = settle ]
  [ "$(pending_of manual_proposed late '{"decisions":{"early":5,"late":null}}')" = confirm ]
  [ "$(pending_of manual_proposed early '{"decisions":{"early":5,"late":null}}')" = wait ]
  [ "$(pending_of decided early '{}' '[{"op":"add_owns","status":"apply"}]')" = apply_decision ]
  [ "$(pending_of decided early '{}' '[{"op":"add_owns","status":"done"}]')" = none ]
  [ "$(pending_of decided early '{}' '[]')" = none ]
  [ "$(pending_of closed early)" = none ]
}

@test "protocol_pending with no thread is wait" {
  run protocol_pending null early '[]' '{}'
  [ "$output" = wait ]
}

may_close() {
  local thread=$1 contested=$2 oe=${3:-'[]'} ol=${4:-'[]'} meta=${5:-'{"complete":true,"started_at":"2026-11-27T10:10:00.000Z"}'} found=${6:-2026-11-27T10:00:00.000Z}
  protocol_may_close "$thread" "$contested" "$oe" "$ol" "$meta" "$found"
}

@test "protocol_may_close: scan must be complete and newer than found_at" {
  local th='{"state":"proposed","resources":["a"]}'
  run may_close "$th" '[]'
  [ "$status" -eq 0 ]
  run may_close "$th" '[]' '[]' '[]' '{"complete":false,"started_at":"2026-11-27T10:10:00.000Z"}'
  [ "$status" -eq 1 ]
  run may_close "$th" '[]' '[]' '[]' '{"complete":true,"started_at":"2026-11-27T09:00:00.000Z"}'
  [ "$status" -eq 1 ]
  run may_close "$th" '[]' '[]' '[]' '{"complete":true,"started_at":"2026-11-27T10:00:00Z"}'
  [ "$status" -eq 1 ]
}

@test "protocol_may_close: an unchanged contested set keeps the thread open, a changed or empty one closes it" {
  local th='{"state":"proposed","resources":["a","b"]}'
  run may_close "$th" '["b","a"]'
  [ "$status" -eq 1 ]
  run may_close "$th" '["a","b","c"]'
  [ "$status" -eq 0 ]
  run may_close "$th" '["a"]'
  [ "$status" -eq 0 ]
  run may_close "$th" '[]'
  [ "$status" -eq 0 ]
}

@test "protocol_may_close: a decided thread with an operation left stays open" {
  local th='{"state":"decided","resources":["a"]}'
  run may_close "$th" '[]' '[{"status":"done"}]' '[{"status":"apply"}]'
  [ "$status" -eq 1 ]
  run may_close "$th" '[]' '[{"status":"done"}]' '[{"status":"done"}]'
  [ "$status" -eq 0 ]
  run may_close "$th" '[]' '[{"status":"conflict"}]' '[]'
  [ "$status" -eq 1 ]
}

@test "protocol_may_close: an escalated thread with an unchanged Overlap stays open" {
  run may_close '{"state":"escalated","resources":["a"]}' '["a"]'
  [ "$status" -eq 1 ]
}

@test "protocol_may_close without a thread record needs only the scan and no current Overlap" {
  run may_close null '[]'
  [ "$status" -eq 0 ]
  run may_close null '["a"]'
  [ "$status" -eq 1 ]
  run may_close null '[]' '[]' '[]' '{"complete":false,"started_at":"2026-11-27T10:10:00.000Z"}'
  [ "$status" -eq 1 ]
}

thread_of() {
  protocol_replay "$(mk_disc d1 "${NOTES[@]}")" "$CTX"
}

@test "protocol_build ready" {
  start
  run protocol_build ready '{}' "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '[.protocol_version, .conflict_id, (.sender | .iid)] | join(",")')" = "1,$CONF,1" ]
}

@test "protocol_build ready twice by the same side is allowed as a no-op duplicate" {
  start
  add 77 decross:ready "$(mk_doc early)"
  run protocol_build ready '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 0 ]
}

@test "protocol_build proposal fills round, based_on and conflict" {
  start
  ready_both
  local content
  content='{"intent_changes":[],"strategy":"defer","contract":"c","order":"o","round":99,"sender":"x"}'
  run protocol_build proposal "$content" "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '.round')" -eq 1 ]
  [ "$(jqr '.based_on | map(.feature) | join(",")')" = "user-service#1,frontend#1" ]
  [ "$(jqr '.conflict | join(",")')" = "$R1" ]
  [ "$(jqr '.sender.iid')" -eq 1 ]
  [ "$(jqr 'has("order")')" = true ]
}

@test "protocol_build proposal by the Late side or in the wrong state is refused with 3" {
  start
  ready_both
  run --separate-stderr protocol_build proposal '{"intent_changes":[],"strategy":"defer","contract":"c"}' "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 3 ]
  reset_notes
  start
  run --separate-stderr protocol_build proposal '{"intent_changes":[],"strategy":"defer","contract":"c"}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 3 ]
}

@test "protocol_build proposal with invalid content is exit 2" {
  start
  ready_both
  run --separate-stderr protocol_build proposal '{"intent_changes":[],"strategy":"magic","contract":"c"}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 2 ]
  run --separate-stderr protocol_build proposal '{"intent_changes":[]}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 2 ]
}

@test "protocol_build proposal after the counter limit is refused with 3" {
  to_proposed
  counter_late 1 3003
  propose 2 "$CTX"
  counter_late 2 "$(( $(next_id) - 1 ))"
  run --separate-stderr protocol_build proposal '{"intent_changes":[],"strategy":"defer","contract":"c"}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 3 ]
}

@test "protocol_build counter and accept reference the open Proposal" {
  to_proposed
  run protocol_build counter '{"reason":"r","alternative":"a"}' "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '[.round, .in_reply_to] | join(",")')" = "1,3003" ]
  run protocol_build accept '{}' "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '.in_reply_to')" -eq 3003 ]
  run --separate-stderr protocol_build accept '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 3 ]
}

@test "protocol_build accept against an intent that changed since the Proposal is refused with 3" {
  to_proposed
  local changed
  changed=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 100)")")
  run --separate-stderr protocol_build accept '{}' "$(thread_of)" "$LF" "$changed"
  [ "$status" -eq 3 ]
}

@test "protocol_build decision: AI path, manual first, manual second" {
  to_accepted
  run protocol_build decision '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '.in_reply_to')" -eq 3003 ]
  reset_notes
  start
  run protocol_build decision "{\"resolution\":\"we talked\",\"intent_changes\":[{\"feature\":\"frontend#1\",\"add_agreed\":[{\"resource\":\"$R1\",\"owner\":\"user-service#1\",\"consumer\":\"frontend#1\"}]}]}" "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '[.resolution, (.based_on | length), (.conflict | length)] | join(",")')" = "we talked,2,1" ]
  reset_notes
  start
  manual_first early 77 "$CTX"
  run protocol_build decision '{}' "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '.in_reply_to')" -eq 3001 ]
  run --separate-stderr protocol_build decision '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 3 ]
}

@test "protocol_build decision in the wrong state is refused with 3" {
  to_proposed
  run --separate-stderr protocol_build decision '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 3 ]
}

@test "protocol_build escalate: any side, decided only with apply_conflict" {
  to_proposed
  run protocol_build escalate '{"reason":"human said no","details":"x"}' "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '.reason')" = "human said no" ]
  reset_notes
  to_decided
  run --separate-stderr protocol_build escalate '{"reason":"no"}' "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 3 ]
  run protocol_build escalate '{"reason":"apply_conflict","details":"op x"}' "$(thread_of)" "$LF" "$CTX"
  [ "$status" -eq 0 ]
}

@test "protocol_build closed follows the close rules" {
  to_proposed
  run protocol_build closed '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '.reason')" = resolved ]
  reset_notes
  to_decided
  set_ops user-service#1 '[{"op":"add_agreed","status":"apply"}]'
  run --separate-stderr protocol_build closed '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 3 ]
  set_ops user-service#1 '[{"op":"add_agreed","status":"done"}]'
  run protocol_build closed '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 0 ]
}

@test "protocol_build refuses every message on a closed thread" {
  to_proposed
  closed_by early 77
  run --separate-stderr protocol_build ready '{}' "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 3 ]
}

@test "protocol_build with a sender outside the pair is refused with 3" {
  start
  run --separate-stderr protocol_build ready '{}' "$(thread_of)" '{"project_id":9,"iid":9}' "$CTX"
  [ "$status" -eq 3 ]
}

@test "a built message posted as a note is read back as valid" {
  start
  ready_both
  local doc
  doc=$(protocol_build proposal '{"intent_changes":[],"strategy":"defer","contract":"c"}' "$(thread_of)" "$EF" "$CTX")
  NOTES+=("$(mk_note "$NID" 77 "$NT" "decross:proposal round=1" "$doc")")
  run_replay "$CTX"
  [ "$(jqr '.state')" = proposed ]
  [ "$(jqr '.ignored | length')" -eq 0 ]
}

@test "a new Proposal written after an intent change is valid: the stale Proposal is moved back first (AT-20, round 1a)" {
  to_proposed
  local changed
  changed=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 14)")")
  propose 2 "$changed"
  run_replay "$changed"
  [ "$(jqr '.ignored | length')" -eq 0 ]
  [ "$(jqr '[.state, .round, .proposal_note_id] | join(",")')" = "proposed,2,3004" ]
}

@test "protocol_build gives the next round after a stale Proposal" {
  to_proposed
  local changed thread
  changed=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 14)")")
  thread=$(protocol_replay "$(mk_disc d1 "${NOTES[@]}")" "$changed")
  [ "$(jq -r .state <<<"$thread")" = negotiating ]
  run protocol_build proposal '{"intent_changes":[],"strategy":"defer","contract":"c"}' "$thread" "$EF" "$changed"
  [ "$status" -eq 0 ]
  [ "$(jqr '.round')" -eq 2 ]
}

@test "a new manual Decision after an intent change is valid" {
  start
  manual_first early 77 "$CTX"
  local changed
  changed=$(mk_ctx "$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)" "$(at 12)")")
  manual_first late 78 "$changed"
  run_replay "$changed"
  [ "$(jqr '.state')" = manual_proposed ]
  [ "$(jqr '.ignored | length')" -eq 0 ]
}

@test "intent_changes with a feature outside the pair is invalid_schema" {
  start
  ready_both
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$CTX" | jq -c '.intent_changes[0].feature = "other#9"')"
  run_replay "$CTX"
  [ "$(jqr '.ignored[0].reason')" = invalid_schema ]
}

@test "intent_changes with a resource id that is not normalized is invalid_schema" {
  start
  ready_both
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$CTX" | jq -c '.intent_changes[0].add_agreed[0].resource = "user-service / endpoints / PATCH /api/v1/users/{id}/roles"')"
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$CTX" | jq -c '.intent_changes[0].add_agreed[0].resource = "just text"')"
  run_replay "$CTX"
  [ "$(jqr '.ignored | map(.reason) | join(",")')" = "invalid_schema,invalid_schema" ]
  [ "$(jqr '.state')" = negotiating ]
}

@test "protocol_build normalizes resource ids and refuses a feature outside the pair" {
  start
  ready_both
  local content
  content=$(jq -nc '{strategy: "defer", contract: "c", intent_changes: [{feature: "user-service#1", remove_owns: ["user-service / endpoints / patch /api/v1/users/{id}/roles"], add_uses: [{resource: "user-service / endpoints / GET /a/:id"}]}]}')
  run protocol_build proposal "$content" "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 0 ]
  [ "$(jqr '.intent_changes[0].remove_owns[0]')" = "user-service / endpoints / PATCH /api/v1/users/{}/roles" ]
  [ "$(jqr '.intent_changes[0].add_uses[0].resource')" = "user-service / endpoints / GET /a/{}" ]
  run --separate-stderr protocol_build proposal "$(jq -c '.intent_changes[0].feature = "zzz#1"' <<<"$content")" "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 2 ]
  run --separate-stderr protocol_build proposal "$(jq -c '.intent_changes[0].remove_owns = ["no parts"]' <<<"$content")" "$(thread_of)" "$EF" "$CTX"
  [ "$status" -eq 2 ]
}

@test "add_agreed with an owner or consumer outside the pair is invalid_schema" {
  start
  ready_both
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$CTX" | jq -c '.intent_changes[0].add_agreed[0].owner = "other#9"')"
  add 77 "decross:proposal round=1" "$(proposal_doc 1 "$CTX" | jq -c '.intent_changes[0].add_agreed[0].consumer = "other#9"')"
  run_replay "$CTX"
  [ "$(jqr '.ignored | map(.reason) | join(",")')" = "invalid_schema,invalid_schema" ]
}

@test "LIVE resolve moves last_edited_at but last_edited_by stays null: the message stays valid" {
  start
  add 77 decross:ready "$(mk_doc early)"
  NOTES[1]=$(jq -c '.last_edited_at = "2026-11-27T11:00:00Z"' <<<"${NOTES[1]}")
  run_replay "$CTX"
  [ "$(jqr '.ignored | length')" -eq 0 ]
}

@test "LIVE a note with last_edited_by set is an edit" {
  start
  add 77 decross:ready "$(mk_doc early)" '"dev-a"'
  run_replay "$CTX"
  [ "$(jqr '.ignored[0].reason')" = edited ]
}

@test "protocol_note_edited is true only for a set last_edited_by" {
  run protocol_note_edited '{"last_edited_by":null,"last_edited_at":"2026-11-27T10:00:05Z"}'
  [ "$status" -eq 1 ]
  run protocol_note_edited '{"last_edited_by":"dev-a"}'
  [ "$status" -eq 0 ]
  run protocol_note_edited '{"id":1}'
  [ "$status" -eq 2 ]
}

@test "protocol_note_edited counts a lastEditedBy without username as edited" {
  run protocol_note_edited '{"last_edited_by":""}'
  [ "$status" -eq 0 ]
}
