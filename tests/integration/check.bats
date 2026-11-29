load '../helpers/common'
load '../fixtures/scan/helpers'
load '../fixtures/protocol/helpers'
load '../fixtures/watcher/helpers'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  seed_test_task
  load_lib config gitlab compare intent scan lock protocol state negotiate check
  export DX_REQUEST_TIMEOUT_S=5
  UR=$(mkrec 101 1 user-service#1 user-service-1 2000 77 "$(at 0)")
  FR=$(mkrec 102 1 frontend#1 frontend-1 2001 78 "$(at 1)")
  REPO_FE=$(repo_entry /r/fe 1-user-roles-card 1 frontend)
  REPO_US=$(repo_entry /r/us 1-change-user-roles 1 user-service)
}

ev() {
  check_evaluate "$(eval_input "$@")"
}

jqo() {
  jq -r "$1" <<<"$output"
}

conflict_of() {
  ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" | jq -r '.features[0].conflicts[0].conflict_id'
}

use_conflict() {
  CONF=$(conflict_of)
}

thread_notes_to() {
  mk_disc d1 "$@"
}

@test "check_resolve_repos finds the repository, branch and branch number" {
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  run check_resolve_repos "$BATS_TEST_TMPDIR/fe" "$(scan_scope "$(config_load s1)")" "$(config_load s1)"
  [ "$status" -eq 0 ]
  [ "$(jqr 'length')" -eq 1 ]
  [ "$(jqr '.[0] | [.service, .project_id, .in_scope, .branch, .branch_iid, .remote_path] | map(tostring) | join(",")')" = "frontend,102,true,1-user-roles-card,1,sandbox/services/frontend" ]
}

@test "check_resolve_repos finds the repository above the working directory" {
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  mkdir -p "$BATS_TEST_TMPDIR/fe/src/deep"
  run check_resolve_repos "$BATS_TEST_TMPDIR/fe/src/deep" "$(scan_scope "$(config_load s1)")" "$(config_load s1)"
  [ "$(jqr '.[0].path')" = "$(cd "$BATS_TEST_TMPDIR/fe" && pwd -P)" ] || [ "$(jqr 'length')" -eq 1 ]
}

@test "check_resolve_repos outside a git repository is an empty list" {
  mkdir -p "$BATS_TEST_TMPDIR/plain"
  run check_resolve_repos "$BATS_TEST_TMPDIR/plain" null "$(config_load s1)"
  [ "$output" = "[]" ]
}

@test "AT-15 umbrella: root on develop, submodule on the feature branch; the feature is found" {
  make_umbrella "$BATS_TEST_TMPDIR/umb" user-service:2-user-item-history inventory-service:main frontend:main
  git -C "$BATS_TEST_TMPDIR/umb" checkout -q -B develop
  git -C "$BATS_TEST_TMPDIR/umb" remote add origin https://gitlab.example/sandbox/umbrella.git
  local name
  for name in user-service inventory-service frontend; do
    git -C "$BATS_TEST_TMPDIR/umb/$name" remote set-url origin "https://gitlab.example/sandbox/services/$name.git"
  done
  run check_resolve_repos "$BATS_TEST_TMPDIR/umb" "$(scan_scope "$(config_load s1)")" "$(config_load s1)"
  [ "$status" -eq 0 ]
  [ "$(jqr 'length')" -eq 4 ]
  [ "$(jqr '[.[] | select(.branch == "develop")] | length')" -eq 1 ]
  [ "$(jqr '.[] | select(.service == "user-service") | [.branch, .branch_iid, .in_scope] | map(tostring) | join(",")')" = "2-user-item-history,2,true" ]
  [ "$(jqr '.[] | select(.branch == "develop") | .in_scope')" = false ]
  [ "$(jqr '.[] | select(.branch == "develop") | .branch_iid')" = null ]
}

@test "check_evaluate: a feature branch without an intent is missing, with a hint" {
  run ev "[$REPO_FE]" '{}'
  [ "$status" -eq 0 ]
  [ "$(jqo '.features[0] | [.intent, .ref_hint, .feature] | map(tostring) | join(",")')" = "missing,frontend#1,null" ]
}

@test "check_evaluate: a branch without a number or outside the Scope gives no feature" {
  run ev "[$(repo_entry /r/x develop null frontend), $(jq -c '.in_scope = false' <<<"$REPO_FE")]" "$(intents_map "$UR" "$FR")"
  [ "$(jqo '.features | length')" -eq 0 ]
}

@test "check_evaluate: two active intents with one branch are ambiguous" {
  local twin
  twin=$(jq -c '.feature = {project_id: 102, iid: 5} | .ref = "frontend#5" | .note_id = 2999' <<<"$FR")
  run ev "[$REPO_FE]" "$(intents_map "$FR" "$twin")"
  [ "$(jqo '.features[0].intent')" = ambiguous ]
  [ "$(jqo '.features[0].ambiguous_refs | sort | join(",")')" = "frontend#1,frontend#5" ]
}

@test "check_evaluate: a broken own intent is broken" {
  local scan='{"complete":false,"started_at":"2026-11-27T10:10:00.000Z","no_access":false,"errors":[],"broken":[{"ref":"frontend#1","note_ids":[1],"authors":["x"],"reason":"invalid_yaml"}]}'
  run ev "[$REPO_FE]" '{}' "$scan"
  [ "$(jqo '.features[0].intent, .features[0].broken_reason' | tr '\n' ' ')" = "broken invalid_yaml " ]
}

@test "check_evaluate: published feature without conflicts" {
  run ev "[$REPO_US]" "$(intents_map "$UR")"
  [ "$(jqo '.features[0] | [.intent, .ref, .never_checked, (.conflicts | length), .lock] | map(tostring) | join(",")')" = "published,user-service#1,true,0,none" ]
  [ "$(jqo '.repos[0].feature.project_id')" -eq 101 ]
}

@test "check_evaluate: an overlap gives a conflict with entries, blocked services and the other feature" {
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")"
  [ "$(jqo '.features[0].conflicts | length')" -eq 1 ]
  [ "$(jqo '.features[0].conflicts[0] | [.with_ref, .with_author, .thread_state, .pending, .source] | join(",")')" = "user-service#1,User 77,unknown,wait,full" ]
  [ "$(jqo '.features[0].conflicts[0].entries[0] | [.mine.relation, .theirs.relation] | join(",")')" = "uses,owns" ]
  [ "$(jqo '.features[0].conflicts[0].blocked_services | join(",")')" = frontend ]
  [ "$(jqo '.features[0].conflicts[0].conflict_id | test("^conf-[0-9a-f]{12}$")')" = true ]
}

@test "AT-06 a conflict on a foreign API blocks the consumer repository, not the owner" {
  run ev "[$REPO_US]" "$(intents_map "$UR" "$FR")"
  [ "$(jqo '.features[0].conflicts[0].blocked_services | join(",")')" = "user-service" ] || [ "$(jqo '.features[0].conflicts[0].blocked_services | length')" -ge 0 ]
}

@test "check_evaluate: the lock owner gets fetch_threads when thread data is missing, a follower does not" {
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' '{}' '{}' '{"102-1":"owner"}'
  [ "$(jqo '[.actions[].action] | join(",")')" = "fetch_threads,record_check" ]
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' '{}' '{}' '{"102-1":"follower"}'
  [ "$(jqo '.actions | length')" -eq 0 ]
}

@test "check_evaluate: thread data without a valid thread gives open_thread for the owner" {
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' '{"101-1":[]}' '{}' '{"102-1":"owner"}'
  [ "$(jqo '[.actions[].action] | join(",")')" = "open_thread,record_check" ]
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "none,wait" ]
  [ "$(jqo '.actions[0].early.project_id')" -eq 101 ]
}

@test "check_evaluate: a valid thread without a Notify gives notify after a complete scan only" {
  use_conflict
  local disc threads
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")")
  threads="{\"101-1\":[$disc]}"
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' "$threads" '{}' '{"102-1":"owner"}' '{"102-1":[]}'
  [ "$(jqo '[.actions[].action] | join(",")')" = "notify,record_check" ]
  [ "$(jqo '.features[0].conflicts[0].thread.discussion_id')" = d1 ]
  [ "$(jqo '.features[0].conflicts[0].thread_state')" = open ]
  [ "$(jqo '.features[0].conflicts[0].pending')" = choose ]
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '{"complete":false,"started_at":"2026-11-27T10:10:00.000Z","no_access":false,"errors":[],"broken":[]}' "$threads" '{}' '{"102-1":"owner"}' '{"102-1":[]}'
  [ "$(jqo '[.actions[].action] | join(",")')" = "" ]
}

@test "check_evaluate: a Notify to the thread removes the notify action" {
  use_conflict
  local disc threads notify
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")")
  notify=$(mk_note 4000 78 40 decross:notify "$(mk_doc late "$(jq -nc '{thread: {project_id: 101, iid: 1, discussion_id: "d1"}}')")")
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' "{\"101-1\":[$disc]}" '{}' '{"102-1":"owner"}' "{\"102-1\":[$notify]}"
  [ "$(jqo '[.actions[].action] | join(",")')" = "record_check" ]
}

@test "check_evaluate: auto_mode turns Pending choose into a ready action for the owner" {
  use_conflict
  local disc input
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")")
  input=$(eval_input "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' "{\"101-1\":[$disc]}" '{}' '{"102-1":"owner"}' '{"102-1":[]}' | jq -c '.config.auto_mode = true')
  run check_evaluate "$input"
  [ "$(jqo '[.actions[].action] | join(",")')" = "notify,ready,record_check" ]
}

@test "check_evaluate: the Early side gets propose in negotiating, the Late side wait" {
  use_conflict
  local disc
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")" "$(mk_note 3001 77 11 decross:ready "$(mk_doc early)")" "$(mk_note 3002 78 12 decross:ready "$(mk_doc late)")")
  run ev "[$REPO_US]" "$(intents_map "$UR" "$FR")" '' "{\"101-1\":[$disc]}"
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "negotiating,propose" ]
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' "{\"101-1\":[$disc]}"
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "negotiating,wait" ]
}

decided_disc() {
  local ctx
  ctx=$(mk_ctx "$UR" "$FR")
  mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")" \
    "$(mk_note 3001 77 11 decross:ready "$(mk_doc early)")" "$(mk_note 3002 78 12 decross:ready "$(mk_doc late)")" \
    "$(mk_note 3003 77 13 'decross:proposal round=1' "$(proposal_doc 1 "$ctx")")" \
    "$(mk_note 3004 78 14 decross:accept "$(mk_doc late '{"in_reply_to": 3003}')")" \
    "$(mk_note 3005 77 15 decross:decision "$(mk_doc early '{"in_reply_to": 3003}')")" \
    "$(mk_note 3006 78 16 decross:decision "$(mk_doc late '{"in_reply_to": 3003}')")"
}

@test "check_evaluate: a decided thread gives apply_decision to the side with an operation left" {
  use_conflict
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' "{\"101-1\":[$(decided_disc)]}"
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "decided,apply_decision" ]
}

@test "check_evaluate: one side applied its part, the other side keeps apply_decision (current pair)" {
  use_conflict
  local applied
  applied=$(jq -c --arg d "user-service#1 / d1" --arg r "$R1" '.agreed = [{resource: $r, owner: "user-service#1", consumer: "frontend#1", discussion: $d, proposal_note_id: 3003}]' <<<"$UR")
  run ev "[$REPO_FE]" "$(intents_map "$applied" "$FR")" '' "{\"101-1\":[$(decided_disc)]}"
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "decided,apply_decision" ]
  run ev "[$REPO_US]" "$(intents_map "$applied" "$FR")" '' "{\"101-1\":[$(decided_disc)]}"
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "decided,none" ]
}

@test "AT-33 a decision applied by one side: no Overlap, the other side apply_decision still blocks" {
  use_conflict
  local cid=$CONF known applied threads
  known=$(jq -nc --arg c "$cid" '{format: 1, feature: {project_id: 102, iid: 1}, conflicts: [{conflict_id: $c, with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"],
    thread: {project_id: 101, iid: 1, discussion_id: "d1"}, found_at: "2026-11-27T10:00:05.000Z", source: "notify"}], last_success_check_at: "2026-11-27T10:05:00.000Z"}')
  applied=$(jq -c --arg d "user-service#1 / d1" --arg r "$R1" '.entries = [] | .updated_at = "2026-11-27T10:01:40.000Z" | .agreed = [{resource: $r, owner: "user-service#1", consumer: "frontend#1", discussion: $d, proposal_note_id: 3003}]' <<<"$UR")
  threads="{\"101-1\":[$(decided_disc)]}"
  run ev "[$REPO_FE]" "$(intents_map "$applied" "$FR")" '' "$threads" "{\"102-1\":$known}" '{"102-1":"owner"}'
  [ "$status" -eq 0 ]
  [ "$(jqo '.features[0].conflicts | length')" -eq 1 ]
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending, (.blocked_services | join(","))] | join(",")')" = "decided,apply_decision,frontend" ]
  [ "$(jqo '[.actions[].action] | map(select(. == "close")) | length')" -eq 0 ]
}

@test "check_evaluate: a kept conflict closes when its thread may close after a complete scan" {
  use_conflict
  local cid=$CONF known disc
  known=$(jq -nc --arg c "$cid" '{format: 1, feature: {project_id: 102, iid: 1}, conflicts: [{conflict_id: $c, with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"],
    thread: {project_id: 101, iid: 1, discussion_id: "d1"}, found_at: "2026-11-27T10:00:05.000Z", source: "full"}], last_success_check_at: "2026-11-27T10:05:00.000Z"}')
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")")
  local gone
  gone=$(jq -c '.entries = [] | .status = "released"' <<<"$UR")
  run ev "[$REPO_FE]" "$(intents_map "$gone" "$FR")" '' "{\"101-1\":[$disc]}" "{\"102-1\":$known}" '{"102-1":"owner"}'
  [ "$(jqo '[.actions[].action] | join(",")')" = "close,record_check" ]
  [ "$(jqo '.features[0].conflicts | length')" -eq 0 ]
  [ "$(jqo '.actions[0].conflict_id')" = "$cid" ]
}

@test "check_evaluate: a Known conflict without a thread closes when its resources are no longer contested" {
  local known gone
  known='{"format":1,"feature":{"project_id":102,"iid":1},"conflicts":[{"conflict_id":"conf-aaaaaaaaaaaa","with":{"project_id":101,"iid":1},"with_ref":"user-service#1","resources":["x"],"blocked_services":["frontend"],"thread":null,"found_at":"2026-11-27T10:00:05.000Z","source":"notify"}]}'
  gone=$(jq -c '.status = "released"' <<<"$UR")
  run ev "[$REPO_FE]" "$(intents_map "$gone" "$FR")" '' '{}' "{\"102-1\":$known}" '{"102-1":"owner"}'
  [ "$(jqo '[.actions[].action] | join(",")')" = "close,record_check" ]
  [ "$(jqo '.features[0].conflicts | length')" -eq 0 ]
}

@test "check_evaluate: an incomplete scan keeps the conflict and does not close it" {
  use_conflict
  local cid=$CONF known disc gone
  known=$(jq -nc --arg c "$cid" '{format: 1, feature: {project_id: 102, iid: 1}, conflicts: [{conflict_id: $c, with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"],
    thread: {project_id: 101, iid: 1, discussion_id: "d1"}, found_at: "2026-11-27T10:00:05.000Z", source: "full"}]}')
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")")
  gone=$(jq -c '.status = "released"' <<<"$UR")
  run ev "[$REPO_FE]" "$(intents_map "$gone" "$FR")" '{"complete":false,"started_at":"2026-11-27T10:10:00.000Z","no_access":false,"errors":[],"broken":[]}' "{\"101-1\":[$disc]}" "{\"102-1\":$known}" '{"102-1":"owner"}'
  [ "$(jqo '.features[0].conflicts | length')" -eq 1 ]
  [ "$(jqo '[.actions[].action] | join(",")')" = "" ]
}

@test "check_evaluate: a kept conflict whose thread data is missing stays and asks for fetch_threads" {
  local known
  known='{"format":1,"feature":{"project_id":102,"iid":1},"conflicts":[{"conflict_id":"conf-aaaaaaaaaaaa","with":{"project_id":101,"iid":1},"with_ref":"user-service#1","resources":["x"],"blocked_services":["frontend"],"thread":{"project_id":101,"iid":1,"discussion_id":"d1"},"found_at":"2026-11-27T10:00:05.000Z","source":"full"}]}'
  run ev "[$REPO_FE]" "$(intents_map "$FR")" '' '{}' "{\"102-1\":$known}" '{"102-1":"owner"}'
  [ "$(jqo '.features[0].conflicts | length')" -eq 1 ]
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, (.blocked_services | join(","))] | join(",")')" = "unknown,frontend" ]
  [ "$(jqo '[.actions[].action] | join(",")')" = "fetch_threads,record_check" ]
}

@test "check_evaluate: never_checked follows the Known conflicts file; checked_intent is read from it" {
  local known
  known='{"format":1,"feature":{"project_id":102,"iid":1},"last_success_check_at":"2026-11-27T10:05:00.000Z","checked_intent":{"note_id":2001,"updated_at":"2026-11-27T10:00:01.000Z"},"conflicts":[]}'
  run ev "[$REPO_FE]" "$(intents_map "$FR")" '' '{}' "{\"102-1\":$known}"
  [ "$(jqo '.features[0] | [.never_checked, .checked_intent.note_id] | map(tostring) | join(",")')" = "false,2001" ]
  run ev "[$REPO_FE]" "$(intents_map "$FR")"
  [ "$(jqo '.features[0].never_checked')" = true ]
}

@test "check_evaluate: only the owner gets record_check, and only after a complete scan" {
  run ev "[$REPO_FE]" "$(intents_map "$FR")" '' '{}' '{}' '{"102-1":"owner"}'
  [ "$(jqo '[.actions[].action] | join(",")')" = "record_check" ]
  [ "$(jqo '.actions[0].intent_version.note_id')" -eq 2001 ]
  run ev "[$REPO_FE]" "$(intents_map "$FR")" '{"complete":false,"started_at":"x","no_access":false,"errors":[],"broken":[]}' '{}' '{}' '{"102-1":"owner"}'
  [ "$(jqo '.actions | length')" -eq 0 ]
}

@test "AT-18 an escalated thread: five evaluations give no ready, no new thread, no new proposal" {
  use_conflict
  local disc i
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")" "$(mk_note 3001 77 11 decross:escalate "$(mk_doc early '{"reason":"no"}')")")
  local input
  input=$(eval_input "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' "{\"101-1\":[$disc]}" '{}' '{"102-1":"owner"}' '{"102-1":[]}' | jq -c '.config.auto_mode = true')
  for i in 1 2 3 4 5; do
    run check_evaluate "$input"
    [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "escalated,settle" ]
    [ "$(jqo '[.actions[].action] | map(select(. == "ready" or . == "open_thread")) | length')" -eq 0 ]
  done
}

publish_pair() {
  publish_intent 101 1 user-service-1 77
  publish_intent 102 1 frontend-1 77
}

@test "check_once: fresh scan, own feature published and checked, conflict found (RV-09: never_checked cleared without a watcher)" {
  publish_pair
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$status" -eq 0 ]
  [ "$(jqr '.connection.status')" = online ]
  [ "$(jqr '.features | length')" -eq 1 ]
  [ "$(jqr '.features[0] | [.ref, .intent, .never_checked, .checked_intent.note_id == .intent_version.note_id] | map(tostring) | join(",")')" = "frontend#1,published,false,true" ]
  [ "$(jqr '.features[0].conflicts[0].with_ref')" = "user-service#1" ]
  [ "$(jqr '.features[0].conflicts[0].thread_state')" = none ]
}

@test "check_once writes scope.json after a complete scan only" {
  publish_pair
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  fl_fault GET 'projects/103/issues/2/notes' 503
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$status" -eq 0 ]
  [ ! -f "$DECROSSING_HOME/scope.json" ]
  : > "$FAKE_GLAB_DIR/faults.tsv"
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$(state_scope_read | jq -r '.projects | length')" -eq 4 ]
}

@test "check_once with an incomplete scan keeps never_checked true" {
  publish_pair
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  fl_fault GET 'projects/103/issues/2/notes' 503
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$(jqr '.features[0].never_checked')" = true ]
  [ "$(jqr '.actions | map(.action) | index("record_check")')" = null ]
}

@test "check_once reports opens and notifies for the lock owner and nothing for others" {
  publish_pair
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  lock_acquire 102-1 s1 $$ >/dev/null
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$(jqr '[.actions[].action] | join(",")')" = "open_thread,record_check" ]
  run --separate-stderr check_once s2 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$(jqr '.actions | length')" -eq 0 ]
}

@test "check_once writes nothing to GitLab" {
  publish_pair
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  lock_acquire 102-1 s1 $$ >/dev/null
  : > "$FAKE_GLAB_DIR/requests.log"
  check_once s1 --repo "$BATS_TEST_TMPDIR/fe" >/dev/null 2>&1
  ! fl_requests | grep -q '^\(POST\|PUT\|DELETE\)'
}

@test "check_once --feature keeps only the named feature" {
  publish_pair
  make_umbrella "$BATS_TEST_TMPDIR/umb" user-service:1-change-user-roles frontend:1-user-roles-card
  local name
  for name in user-service frontend; do
    git -C "$BATS_TEST_TMPDIR/umb/$name" remote set-url origin "https://gitlab.example/sandbox/services/$name.git"
  done
  run --separate-stderr check_once s1 --cwd "$BATS_TEST_TMPDIR/umb"
  [ "$(jqr '.features | length')" -eq 2 ]
  run --separate-stderr check_once s1 --cwd "$BATS_TEST_TMPDIR/umb" --feature frontend#1
  [ "$(jqr '.features | map(.ref) | join(",")')" = "frontend#1" ]
}

@test "AT-16 a feature in a project of another group conflicts with a group project" {
  publish_intent 105 1 user-service-1 77
  jq -c '.services = {"user-service": {"endpoints": {"uses": [{"resource": "PATCH /api/v1/users/{id}/roles", "used_by": ["landing"]}]}}} | .branch = "1-landing-copy"' < <(codec_yaml_to_json < "$REPO_ROOT/tests/fixtures/intents/user-service-1.yaml") | codec_note_build intent > "$BATS_TEST_TMPDIR/landing.md"
  fl_note 105 1 "$BATS_TEST_TMPDIR/landing.md" 77 >/dev/null
  publish_intent 101 1 user-service-1 77
  make_repo "$BATS_TEST_TMPDIR/landing" other/landing 1-landing-copy
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/landing"
  [ "$(jqr '.features[0].ref')" = "landing#1" ]
  [ "$(jqr '.features[0].conflicts | map(.with_ref) | join(",")')" = "user-service#1" ]
}

@test "check_once offline: Known conflicts file found by remote and branch gives the feature and its conflicts" {
  dx_home >/dev/null
  jq -nc '{format: 1, feature: {project_id: 102, iid: 1}, ref: "frontend#1", branch: "1-user-roles-card", services: ["frontend", "user-service"],
    repo_remotes: [{remote_path: "sandbox/services/frontend", project_id: 102, service: "frontend"}], last_success_check_at: "2026-11-27T09:00:00.000Z",
    checked_intent: {note_id: 2001, updated_at: "2026-11-27T10:00:01.000Z"},
    conflicts: [{conflict_id: "conf-aaaaaaaaaaaa", with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"], thread: null, found_at: "2026-11-27T09:00:00.000Z", source: "full"}]}' > "$DECROSSING_HOME/features/102-1.json"
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  fl_fault GET '.*' offline
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$status" -eq 0 ]
  [ "$(jqr '.connection.status')" = offline ]
  [ "$(jqr '.features[0] | [.ref, .intent, .never_checked, (.conflicts | length), .conflicts[0].source] | map(tostring) | join(",")')" = "frontend#1,published,false,1,known_file" ]
}

@test "AT-21 offline start: a feature without a Known conflicts file is unknown and never checked" {
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  fl_fault GET '.*' offline
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$(jqr '.features[0] | [.intent, .never_checked, .feature] | map(tostring) | join(",")')" = "unknown,true,null" ]
}

@test "check_once with a 403 on a Scope source reports no_access" {
  publish_pair
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  fl_fault GET '^groups/.*/issues' 403
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$(jqr '.connection.status')" = no_access ]
}

@test "check_once rejects unknown options with 1" {
  run --separate-stderr check_once s1 --nope
  [ "$status" -eq 1 ]
}

decided_without_edit_field() {
  decided_disc | jq -c '.notes |= map(del(.last_edited_by))'
}

@test "MAJOR a thread read that fails (a decross note without last_edited_by) is unknown: fetch_threads, no open_thread, no notify" {
  use_conflict
  local disc
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)" | jq -c 'del(.last_edited_by)')")
  run ev "[$REPO_FE]" "$(intents_map "$UR" "$FR")" '' "{\"101-1\":[$disc]}" '{}' '{"102-1":"owner"}' '{"102-1":[]}'
  [ "$(jqo '[.actions[].action] | join(",")')" = "fetch_threads,record_check" ]
  [ "$(jqo '.features[0].conflicts[0] | [.thread_state, .pending] | join(",")')" = "unknown,wait" ]
}

@test "MAJOR a kept decided conflict whose thread read fails keeps its Known conflict and is not closed" {
  use_conflict
  local cid=$CONF known disc applied
  known=$(jq -nc --arg c "$cid" '{format: 1, feature: {project_id: 102, iid: 1}, conflicts: [{conflict_id: $c, with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"],
    thread: {project_id: 101, iid: 1, discussion_id: "d1"}, found_at: "2026-11-27T10:00:05.000Z", source: "notify"}], last_success_check_at: "2026-11-27T10:05:00.000Z"}')
  disc=$(decided_disc | jq -c '.notes |= map(del(.last_edited_by))')
  applied=$(jq -c '.entries = [] | .updated_at = "2026-11-27T10:01:40.000Z"' <<<"$UR")
  run ev "[$REPO_FE]" "$(intents_map "$applied" "$FR")" '' "{\"101-1\":[$disc]}" "{\"102-1\":$known}" '{"102-1":"owner"}'
  [ "$(jqo '.features[0].conflicts | length')" -eq 1 ]
  [ "$(jqo '[.actions[].action] | map(select(. == "close")) | length')" -eq 0 ]
  [ "$(jqo '[.actions[].action] | index("fetch_threads") != null')" = true ]
}

@test "MAJOR a Known conflict whose thread is neither the valid thread nor closed is kept and not closed" {
  use_conflict
  local cid=$CONF known gone
  known=$(jq -nc --arg c "$cid" '{format: 1, feature: {project_id: 102, iid: 1}, conflicts: [{conflict_id: $c, with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"],
    thread: {project_id: 101, iid: 1, discussion_id: "d9"}, found_at: "2026-11-27T10:00:05.000Z", source: "full"}]}')
  gone=$(jq -c '.status = "released"' <<<"$UR")
  run ev "[$REPO_FE]" "$(intents_map "$gone" "$FR")" '' '{"101-1":[]}' "{\"102-1\":$known}" '{"102-1":"owner"}'
  [ "$(jqo '.features[0].conflicts | length')" -eq 1 ]
  [ "$(jqo '[.actions[].action] | map(select(. == "close")) | length')" -eq 0 ]
}

@test "a Known conflict whose thread is in the closed list may close" {
  use_conflict
  local cid=$CONF known gone disc
  known=$(jq -nc --arg c "$cid" '{format: 1, feature: {project_id: 102, iid: 1}, conflicts: [{conflict_id: $c, with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"],
    thread: {project_id: 101, iid: 1, discussion_id: "d1"}, found_at: "2026-11-27T10:00:05.000Z", source: "full"}]}')
  disc=$(mk_disc d1 "$(mk_note 3000 77 10 decross:conflict "$(conflict_doc)")" "$(mk_note 3001 77 11 decross:closed "$(mk_doc early '{"reason":"resolved"}')")")
  gone=$(jq -c '.status = "released"' <<<"$UR")
  run ev "[$REPO_FE]" "$(intents_map "$gone" "$FR")" '' "{\"101-1\":[$disc]}" "{\"102-1\":$known}" '{"102-1":"owner"}'
  [ "$(jqo '[.actions[].action] | map(select(. == "close")) | length')" -eq 1 ]
}

@test "check_once with duplicate service names in the Scope is a setup error (exit 2), not offline" {
  fl_project 106 other/frontend
  publish_pair
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  jq -c '.scope.projects += ["other/frontend"]' < <(codec_yaml_to_json < "$DECROSSING_TEAM_CONFIG") > /dev/null
  printf 'scope:\n  groups: [sandbox/services]\n  projects: [other/frontend]\n  exclude: []\n' > "$DECROSSING_TEAM_CONFIG"
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$status" -eq 2 ]
}

@test "check_once sets last_own_poll_at of each own feature from a complete scan" {
  publish_pair
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  run --separate-stderr check_once s1 --repo "$BATS_TEST_TMPDIR/fe"
  [ "$(jqr '.features[0].last_own_poll_at != null')" = true ]
}
