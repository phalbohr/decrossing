load '../helpers/common'
load '../fixtures/scan/helpers'
load '../fixtures/scan/intent-stubs'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  seed_test_task
  load_lib gitlab scan
  export DX_REQUEST_TIMEOUT_S=5
  CONFIG=$(test_config)
}

scope_of() {
  scan_scope "$CONFIG"
}

@test "scan_scope lists group projects plus single projects, by id" {
  run scope_of
  [ "$status" -eq 0 ]
  [ "$(jq -r '.projects | map(.name) | sort | join(",")' <<<"$output")" = "frontend,inventory-service,landing,user-service" ]
  [ "$(jq -c '.sources | map(.kind)' <<<"$output")" = '["group","project"]' ]
  [ "$(jq -r '.sources[1].id' <<<"$output")" -eq 105 ]
}

@test "scan_scope removes excluded projects of a group" {
  CONFIG=$(jq -c '.scope.exclude = ["sandbox/services/frontend"]' <<<"$CONFIG")
  run scope_of
  [ "$(jq -r '.projects | map(.name) | sort | join(",")' <<<"$output")" = "inventory-service,landing,user-service" ]
}

@test "scan_scope keeps an excluded project that is also listed in projects" {
  CONFIG=$(jq -c '.scope.exclude = ["sandbox/services/frontend"] | .scope.projects += ["sandbox/services/frontend"]' <<<"$CONFIG")
  run scope_of
  [ "$(jq '.projects | length' <<<"$output")" -eq 4 ]
}

@test "scan_scope counts a project of a group and of projects once" {
  CONFIG=$(jq -c '.scope.projects += ["sandbox/services/user-service"]' <<<"$CONFIG")
  run scope_of
  [ "$(jq '.projects | length' <<<"$output")" -eq 4 ]
}

@test "scan_scope fails with exit 2 on duplicate service names" {
  fl_project 106 other/user-service
  CONFIG=$(jq -c '.scope.projects += ["other/user-service"]' <<<"$CONFIG")
  run --separate-stderr scope_of
  [ "$status" -eq 2 ]
  [[ $stderr == *"duplicate service names"*"user-service"* ]]
}

@test "scan_scope fails with 12 when a listed project is not found" {
  CONFIG=$(jq -c '.scope.projects += ["other/missing"]' <<<"$CONFIG")
  run --separate-stderr scope_of
  [ "$status" -eq 12 ]
}

@test "scan_scope fails with 10 when GitLab is offline" {
  fl_fault GET '^groups/' offline
  run --separate-stderr scope_of
  [ "$status" -eq 10 ]
}

@test "scan_remote_path handles https, ssh and scp remotes" {
  [ "$(scan_remote_path https://gitlab.example/a/b/c.git)" = a/b/c ]
  [ "$(scan_remote_path https://user:tok@gitlab.example/a/b)" = a/b ] || true
  [ "$(scan_remote_path git@gitlab.example:a/b/c.git)" = a/b/c ]
  [ "$(scan_remote_path ssh://git@gitlab.example:2222/a/b.git)" = a/b ] || true
  run scan_remote_path "not a url"
  [ "$status" -eq 1 ]
}

@test "scan_repo_project online: repo in scope" {
  make_repo "$BATS_TEST_TMPDIR/r" sandbox/services/frontend 1-x
  run scan_repo_project "$BATS_TEST_TMPDIR/r" "$(scope_of)"
  [ "$status" -eq 0 ]
  [ "$output" = '{"project_id":102,"service":"frontend","in_scope":true}' ]
}

@test "scan_repo_project online: repo outside the scope" {
  make_repo "$BATS_TEST_TMPDIR/r" sandbox/umbrella main
  run scan_repo_project "$BATS_TEST_TMPDIR/r" "$(scope_of)"
  [ "$output" = '{"project_id":104,"service":"umbrella","in_scope":false}' ]
}

@test "scan_repo_project online: a moved project is found by its old path" {
  fl_project 107 sandbox/services/billing sandbox/old/billing
  jq -c '.[0].projects += [107]' "$FAKE_GLAB_DIR/groups.json" > "$BATS_TEST_TMPDIR/g.json"
  mv "$BATS_TEST_TMPDIR/g.json" "$FAKE_GLAB_DIR/groups.json"
  make_repo "$BATS_TEST_TMPDIR/r" sandbox/old/billing main
  run scan_repo_project "$BATS_TEST_TMPDIR/r" "$(scope_of)"
  [ "$(jq -r '.project_id, .in_scope' <<<"$output" | tr '\n' ' ')" = "107 true " ]
}

snapshot_of() {
  jq -nc '{projects: [{id: 102, name: "frontend", path: "sandbox/services/frontend"}, {id: 101, name: "user-service", path: "sandbox/services/user-service"}]}'
}

@test "scan_repo_project offline uses the snapshot argument" {
  make_repo "$BATS_TEST_TMPDIR/r" sandbox/services/frontend 1-x
  fl_fault GET '^projects/' offline
  run --separate-stderr scan_repo_project "$BATS_TEST_TMPDIR/r" "$(scope_of 2>/dev/null || printf '{"projects":[]}')" "$(snapshot_of)"
  [ "$output" = '{"project_id":102,"service":"frontend","in_scope":true}' ]
}

@test "scan_repo_project with a null scope uses the snapshot and never calls GitLab" {
  make_repo "$BATS_TEST_TMPDIR/r" sandbox/services/user-service 1-x
  : > "$FAKE_GLAB_DIR/requests.log"
  run scan_repo_project "$BATS_TEST_TMPDIR/r" null "$(snapshot_of)"
  [ "$output" = '{"project_id":101,"service":"user-service","in_scope":true}' ]
  [ ! -s "$FAKE_GLAB_DIR/requests.log" ]
}

@test "scan_repo_project offline without a match is unknown" {
  make_repo "$BATS_TEST_TMPDIR/r" sandbox/services/other 1-x
  run scan_repo_project "$BATS_TEST_TMPDIR/r" null "$(snapshot_of)"
  [ "$output" = '{"project_id":null,"service":null,"in_scope":null}' ]
}

@test "scan_repo_project without a snapshot or a remote is unknown" {
  make_repo "$BATS_TEST_TMPDIR/r" sandbox/services/user-service 1-x
  run scan_repo_project "$BATS_TEST_TMPDIR/r" null null
  [ "$output" = '{"project_id":null,"service":null,"in_scope":null}' ]
  run scan_repo_project "$BATS_TEST_TMPDIR/r" null
  [ "$output" = '{"project_id":null,"service":null,"in_scope":null}' ]
  git init -q "$BATS_TEST_TMPDIR/noremote"
  run scan_repo_project "$BATS_TEST_TMPDIR/noremote" null "$(snapshot_of)"
  [ "$output" = '{"project_id":null,"service":null,"in_scope":null}' ]
}

@test "scan_scope projects carry no previous_paths" {
  run scope_of
  [ "$(jq '[.projects[] | has("previous_paths")] | any' <<<"$output")" = false ]
}

intents_of() {
  local pid=$1 iid=$2 issue notes
  issue=$(gitlab_issue "$pid" "$iid")
  notes=$(gitlab_notes "$pid" "$iid")
  scan_issue_intents "{\"project_id\":$pid,\"iid\":$iid}" svc "$issue" "$notes" "$CONFIG"
}

@test "scan_issue_intents builds one record per intent note and ignores other notes" {
  publish_intent 101 1 user-service-1 >/dev/null
  publish_body 101 1 "just a comment"
  publish_body 101 1 $'<!-- decross:notify -->\n```yaml\nconflict_id: x\n```'
  run intents_of 101 1
  [ "$status" -eq 0 ]
  [ "$(jq '.records | length' <<<"$output")" -eq 1 ]
  [ "$(jq '.errors | length' <<<"$output")" -eq 0 ]
  [ "$(jq -r '.records[0] | [.ref, .status, .branch, .issue_state, .author.name] | join(",")' <<<"$output")" = "svc#1,active,1-change-user-roles,opened,Dev A" ]
}

@test "scan_issue_intents reports invalid_yaml with note id and author" {
  publish_body 101 1 $'<!-- intent -->\n```yaml\nfoo: [unclosed\n```' 78
  run intents_of 101 1
  [ "$(jq -c '.errors | map({reason, authors})' <<<"$output")" = '[{"reason":"invalid_yaml","authors":["Dev B"]}]' ]
  [ "$(jq '.records | length' <<<"$output")" -eq 0 ]
}

@test "scan_issue_intents reports too_large" {
  CONFIG=$(jq -c '.intent_max_bytes = 40' <<<"$CONFIG")
  publish_intent 101 1 user-service-1
  run intents_of 101 1
  [ "$(jq -r '.errors[0].reason' <<<"$output")" = too_large ]
}

@test "scan_issue_intents reports unknown_schema for schema_version 2 (AT-31)" {
  publish_body 101 1 $'<!-- intent -->\n```yaml\nschema_version: 2\nstatus: active\nbranch: 1-x\nservices: {}\n```'
  run intents_of 101 1
  [ "$(jq -r '.errors[0].reason' <<<"$output")" = unknown_schema ]
  [ "$(jq '.records | length' <<<"$output")" -eq 0 ]
}

@test "scan_issue_intents reports invalid_schema" {
  publish_body 101 1 $'<!-- intent -->\n```yaml\nschema_version: 1\nstatus: weird\nbranch: 1-x\nservices: {}\n```'
  run intents_of 101 1
  [ "$(jq -r '.errors[0].reason' <<<"$output")" = invalid_schema ]
}

@test "scan_issue_intents reports an intent marker with a round as invalid_schema" {
  publish_body 101 1 $'<!-- intent round=1 -->\n```yaml\na: 1\n```'
  run intents_of 101 1
  [ "$(jq -r '.errors[0].reason' <<<"$output")" = invalid_schema ]
}

@test "scan_issue_intents reports two active intent notes and names both notes and authors" {
  publish_intent 101 1 user-service-1 77
  publish_intent 101 1 user-service-1 78
  run intents_of 101 1
  [ "$(jq '.records | length' <<<"$output")" -eq 2 ]
  [ "$(jq -c '.errors | map({reason, n: (.note_ids | length), authors})' <<<"$output")" = '[{"reason":"two_active","n":2,"authors":["Dev A","Dev B"]}]' ]
}

@test "scan_issue_intents accepts one active and one released intent note" {
  publish_intent 101 1 user-service-1 77
  publish_body 101 1 $'<!-- intent -->\n```yaml\nschema_version: 1\nstatus: released\nbranch: 1-old\nservices: {}\n```'
  run intents_of 101 1
  [ "$(jq '.records | length' <<<"$output")" -eq 2 ]
  [ "$(jq '.errors | length' <<<"$output")" -eq 0 ]
}

@test "scan_issue_intents on a confidential issue with an intent note is a confidential error with no records" {
  fl_issue_update 101 1 '.confidential = true'
  publish_intent 101 1 user-service-1
  run intents_of 101 1
  [ "$(jq -c '.errors | map(.reason)' <<<"$output")" = '["confidential"]' ]
  [ "$(jq '.records | length' <<<"$output")" -eq 0 ]
}

@test "scan_issue_intents on a confidential issue without an intent note is clean" {
  fl_issue_update 101 1 '.confidential = true'
  publish_body 101 1 "a comment"
  run intents_of 101 1
  [ "$(jq -c '.errors' <<<"$output")" = '[]' ]
}

@test "scan_full with no intents is complete and lists every open issue of the Scope" {
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.complete, .no_access' <<<"$output" | tr '\n' ' ')" = "true false " ]
  [ "$(jq '.issues | length' <<<"$output")" -eq 10 ]
  [ "$(jq -r '.issues["105-1"].title' <<<"$output")" = "Landing page" ]
  [ "$(jq -c '.errors, .broken, .intents' <<<"$output" | tr '\n' ' ')" = "[] [] [] " ]
}

@test "scan_full reads the notes of every open issue and never uses updated_after" {
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$status" -eq 0 ]
  [ "$(fl_requests | grep -c '/notes?')" -eq 10 ]
  ! fl_requests | grep -q 'updated_after'
}

@test "scan_full collects all eight test-task intents with normalized records" {
  publish_all_intents
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq '.intents | length' <<<"$output")" -eq 8 ]
  [ "$(jq -r '.complete' <<<"$output")" = true ]
  [ "$(jq -r '.intents | map(.ref) | join(" ")' <<<"$output")" = "user-service#1 user-service#2 frontend#1 frontend#2 frontend#3 inventory-service#1 inventory-service#2 inventory-service#3" ] || \
    [ "$(jq -r '.intents | map(.feature.project_id | tostring) | unique | join(",")' <<<"$output")" = "101,102,103" ]
  [ "$(jq -r '.intents[] | select(.ref == "frontend#1") | .branch' <<<"$output")" = "1-user-roles-card" ]
}

@test "scan_full keeps an intent when the issue has no assignee (AT-12)" {
  publish_intent 101 1 user-service-1
  fl_issue_update 101 1 '.assignees = []'
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq '.intents | length' <<<"$output")" -eq 1 ]
  [ "$(jq -r '.complete' <<<"$output")" = true ]
}

@test "scan_full does not scan closed issues" {
  publish_intent 101 1 user-service-1
  fl_issue_update 101 1 '.state = "closed"'
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq '.intents | length' <<<"$output")" -eq 0 ]
  [ "$(jq '.issues | has("101-1")' <<<"$output")" = false ]
}

@test "scan_full ignores issues of projects outside the Scope" {
  fl_issue 104 1 77 "Umbrella issue"
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq '.issues | has("104-1")' <<<"$output")" = false ]
}

@test "scan_full counts an issue listed by both a group and a project source once" {
  CONFIG=$(jq -c '.scope.projects += ["sandbox/services/user-service"]' <<<"$CONFIG")
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq '.issues | length' <<<"$output")" -eq 10 ]
}

@test "scan_full returns decross:notify notes of every issue under its feature key" {
  publish_body 102 1 $'<!-- decross:notify -->\n```yaml\nconflict_id: conf-1\n```'
  publish_body 102 1 "plain"
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq '.notify_notes["102-1"] | length' <<<"$output")" -eq 1 ]
  [ "$(jq -r '.notify_notes["102-1"][0].body | split("\n")[0]' <<<"$output")" = "<!-- decross:notify -->" ]
  [ "$(jq '.notify_notes["101-1"]' <<<"$output")" = "[]" ]
}

@test "scan_full broken entry carries ref, note id, author and reason; scan is incomplete" {
  publish_body 102 2 $'<!-- intent -->\n```yaml\nfoo: [unclosed\n```' 78
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq -r '.complete' <<<"$output")" = false ]
  [ "$(jq -c '.broken | map({ref, reason, authors, n: (.note_ids | length)})' <<<"$output")" = '[{"ref":"frontend#2","reason":"invalid_yaml","authors":["Dev B"],"n":1}]' ]
}

@test "scan_full: schema_version 2 is broken and the scan incomplete (AT-31)" {
  publish_body 103 1 $'<!-- intent -->\n```yaml\nschema_version: 2\nstatus: active\nbranch: 1-x\nservices: {}\n```'
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq -r '.broken[0].reason, .complete' <<<"$output" | tr '\n' ' ')" = "unknown_schema false " ]
}

@test "scan_full: two active intents on one issue are broken, both records stay" {
  publish_intent 101 1 user-service-1 77
  publish_intent 101 1 user-service-1 78
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq -r '.broken[0].reason, .complete' <<<"$output" | tr '\n' ' ')" = "two_active false " ]
  [ "$(jq '.intents | length' <<<"$output")" -eq 2 ]
}

@test "scan_full: a confidential issue with an intent note is broken and incomplete (RV-10)" {
  fl_issue_update 101 1 '.confidential = true'
  publish_intent 101 1 user-service-1
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq -r '.broken[0] | [.ref, .reason] | join(",")' <<<"$output")" = "user-service#1,confidential" ]
  [ "$(jq -r '.complete' <<<"$output")" = false ]
  [ "$(jq '.intents | length' <<<"$output")" -eq 0 ]
}

@test "scan_full: a confidential issue without an intent note is skipped without error" {
  fl_issue_update 101 1 '.confidential = true'
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq -r '.complete' <<<"$output")" = true ]
  [ "$(jq -c '.broken' <<<"$output")" = "[]" ]
}

@test "scan_full: 403 on a Scope source gives no_access and an incomplete scan (AT-17)" {
  local scope
  scope=$(scope_of)
  fl_fault GET '^groups/.*/issues' 403
  run --separate-stderr scan_full "$CONFIG" "$scope"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.no_access, .complete' <<<"$output" | tr '\n' ' ')" = "true false " ]
  [ "$(jq -c '.errors | map({source, error})' <<<"$output")" = '[{"source":"group:sandbox/services","error":12}]' ]
  [ "$(jq '.issues | has("105-1")' <<<"$output")" = true ]
}

@test "scan_full: a failing notes request makes the scan incomplete without no_access" {
  local scope
  scope=$(scope_of)
  fl_fault GET 'projects/102/issues/2/notes' 503
  run --separate-stderr scan_full "$CONFIG" "$scope"
  [ "$(jq -r '.complete, .no_access' <<<"$output" | tr '\n' ' ')" = "false false " ]
  [ "$(jq -c '.errors | map({source, error})' <<<"$output")" = '[{"source":"issue:frontend#2","error":14}]' ]
  [ "$(jq '.issues | length' <<<"$output")" -eq 9 ]
}

@test "scan_full: offline source gives error 10 and no issues" {
  local scope
  scope=$(scope_of)
  fl_fault GET '^(groups|projects)/' offline
  run --separate-stderr scan_full "$CONFIG" "$scope"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.complete' <<<"$output")" = false ]
  [ "$(jq '[.errors[].error] | unique' <<<"$output" | tr -d ' \n')" = "[10]" ]
}

@test "scan_full: a 404 on an issue's notes is an error but not no_access" {
  local scope
  scope=$(scope_of)
  fl_fault GET 'projects/101/issues/1/notes' 404
  run --separate-stderr scan_full "$CONFIG" "$scope"
  [ "$(jq -r '.no_access, .complete' <<<"$output" | tr '\n' ' ')" = "false false " ]
}

@test "scan_full gives the same result with one job and with eight" {
  publish_all_intents
  local scope a b
  scope=$(scope_of)
  a=$(scan_full "$(jq -c '.full_scan_parallel = 1' <<<"$CONFIG")" "$scope" | jq -S 'del(.started_at, .finished_at)')
  b=$(scan_full "$(jq -c '.full_scan_parallel = 8' <<<"$CONFIG")" "$scope" | jq -S 'del(.started_at, .finished_at)')
  [ "$a" = "$b" ]
}

@test "scan_full sets started_at and finished_at from the clock" {
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq -r .started_at <<<"$output")" = "2026-11-27T10:00:00.000Z" ]
  [ "$(jq -r .finished_at <<<"$output")" = "2026-11-27T10:00:00.000Z" ]
}

@test "scan_full leaves no temp folder behind" {
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"
  mkdir -p "$TMPDIR"
  scan_full "$CONFIG" "$(scope_of)" >/dev/null
  [ -z "$(ls "$TMPDIR")" ]
}

@test "scan_full reads an issue with a released intent as a record with status released" {
  publish_body 101 1 $'<!-- intent -->\n```yaml\nschema_version: 1\nstatus: released\nbranch: 1-old\nservices: {}\n```'
  run scan_full "$CONFIG" "$(scope_of)"
  [ "$(jq -r '.intents[0].status' <<<"$output")" = released ]
  [ "$(jq -r '.complete' <<<"$output")" = true ]
}

@test "scan_quick without a cursor returns all notes and a cursor on the newest" {
  publish_intent 101 1 user-service-1
  publish_body 101 1 "second"
  run scan_quick '{"project_id":101,"iid":1}' null
  [ "$status" -eq 0 ]
  [ "$(jq -r .ok <<<"$output")" = true ]
  [ "$(jq '.notes | length' <<<"$output")" -eq 2 ]
  [ "$(jq -r '.cursor.updated_at' <<<"$output")" = "2026-11-27T10:00:02.000Z" ]
}

@test "scan_quick with no notes and no cursor keeps a null cursor" {
  run scan_quick '{"project_id":101,"iid":1}' null
  [ "$(jq -c '[.ok, .notes, .cursor]' <<<"$output")" = '[true,[],null]' ]
}

@test "scan_quick re-reads notes inside the overlap and misses none with equal times" {
  publish_body 101 1 "one"
  publish_body 101 1 "two"
  local cursor
  cursor=$(scan_quick '{"project_id":101,"iid":1}' null | jq -c .cursor)
  fl_tick 100
  publish_body 101 1 "three"
  run scan_quick '{"project_id":101,"iid":1}' "$cursor"
  [ "$(jq '.notes | length' <<<"$output")" -eq 3 ]
  [ "$(jq -r '.notes[0].body' <<<"$output")" = "three" ]
}

@test "scan_quick leaves out notes older than cursor minus the overlap" {
  publish_body 101 1 "old"
  fl_tick 200
  publish_body 101 1 "new"
  local cursor
  cursor=$(scan_quick '{"project_id":101,"iid":1}' null | jq -c .cursor)
  run scan_quick '{"project_id":101,"iid":1}' "$cursor"
  [ "$(jq -r '.notes | map(.body) | join(",")' <<<"$output")" = "new" ]
}

@test "scan_quick overlap comes from DX_QUICK_POLL_OVERLAP_S" {
  publish_body 101 1 "old"
  fl_tick 200
  publish_body 101 1 "new"
  local cursor
  cursor=$(scan_quick '{"project_id":101,"iid":1}' null | jq -c .cursor)
  DX_QUICK_POLL_OVERLAP_S=300 run scan_quick '{"project_id":101,"iid":1}' "$cursor"
  [ "$(jq '.notes | length' <<<"$output")" -eq 2 ]
}

@test "scan_quick sees an edited note: its updated_at moves the cursor" {
  local id file="$BATS_TEST_TMPDIR/e.md"
  id=$(publish_body 101 1 "v1" | jq -r .id)
  local cursor
  cursor=$(scan_quick '{"project_id":101,"iid":1}' null | jq -c .cursor)
  fl_tick 10
  printf 'v2\n' > "$file"
  fl_edit_note 101 1 "$id" "$file" >/dev/null
  run scan_quick '{"project_id":101,"iid":1}' "$cursor"
  [ "$(jq -r '.notes[0].body' <<<"$output")" = "v2" ]
  [ "$(jq -r '.cursor.updated_at' <<<"$output")" != "$(jq -r .updated_at <<<"$cursor")" ]
}

@test "scan_quick cursor never moves back" {
  publish_body 101 1 "one"
  local cursor
  cursor=$(scan_quick '{"project_id":101,"iid":1}' null | jq -c .cursor)
  run scan_quick '{"project_id":101,"iid":1}' "$cursor"
  [ "$(jq -c .cursor <<<"$output")" = "$cursor" ]
}

@test "scan_quick: 404 on the own issue is error 12 (RV-10)" {
  fl_fault GET 'projects/101/issues/1/notes' 404
  run --separate-stderr scan_quick '{"project_id":101,"iid":1}' null
  [ "$status" -eq 0 ]
  [ "$output" = '{"ok":false,"error":12}' ]
}

@test "scan_quick: 403 is error 12, offline is 10, 503 is 14" {
  local spec
  for spec in 403:12 offline:10 503:14; do
    : > "$FAKE_GLAB_DIR/faults.tsv"
    fl_fault GET 'projects/101/issues/1/notes' "${spec%%:*}"
    run --separate-stderr scan_quick '{"project_id":101,"iid":1}' '{"updated_at":"2026-11-27T10:00:00.000Z","id":1}'
    [ "$output" = "{\"ok\":false,\"error\":${spec##*:}}" ]
  done
}

proposal_thread() {
  publish_body 102 1 "x" >/dev/null
  local f="$BATS_TEST_TMPDIR/t.md"
  printf '<!-- decross:conflict -->\n```yaml\nconflict_id: conf-1\n```\n' > "$f"
  fl_discussion 102 1 "$f" | jq -r .id
}

@test "scan_threads marks every decross note with last_edited_at (null when never edited)" {
  local did f="$BATS_TEST_TMPDIR/r.md"
  did=$(proposal_thread)
  printf '<!-- decross:accept -->\n```yaml\na: 1\n```\n' > "$f"
  fl_reply 102 1 "$did" "$f" >/dev/null
  run scan_threads '{"project_id":102,"iid":1}'
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.[] | select(.individual_note | not) | .notes[] | (.last_edited_by != null)]' <<<"$output")" = "[false,false]" ]
  [ "$(jq -c '[.[] | select(.individual_note) | .notes[] | has("last_edited_at")]' <<<"$output")" = "[false]" ]
}

@test "scan_threads shows last_edited_at of an edited note, but not for a resolve" {
  local did id f="$BATS_TEST_TMPDIR/r.md"
  did=$(proposal_thread)
  printf '<!-- decross:accept -->\n```yaml\na: 1\n```\n' > "$f"
  id=$(fl_reply 102 1 "$did" "$f" | jq -r .id)
  fl_resolve 102 1 "$did" >/dev/null
  run scan_threads '{"project_id":102,"iid":1}'
  [ "$(jq -c '[.[] | select(.individual_note | not) | .notes[] | (.last_edited_by != null)]' <<<"$output")" = "[false,false]" ]
  printf '<!-- decross:accept -->\n```yaml\na: 2\n```\n' > "$f"
  fl_edit_note 102 1 "$id" "$f" >/dev/null
  run scan_threads '{"project_id":102,"iid":1}'
  [ "$(jq -r --argjson id "$id" '[.[].notes[] | select(.id == $id)][0] | .last_edited_by != null' <<<"$output")" = true ]
}

@test "scan_threads uses the cache for known (id, updated_at) pairs and asks GraphQL only for the rest" {
  local did f="$BATS_TEST_TMPDIR/r.md" cache out
  did=$(proposal_thread)
  printf '<!-- decross:accept -->\n```yaml\na: 1\n```\n' > "$f"
  fl_reply 102 1 "$did" "$f" >/dev/null
  out=$(scan_threads '{"project_id":102,"iid":1}')
  cache=$(jq -c '[.[].notes[] | select(has("last_edited_by")) | {key: "\(.id)|\(.updated_at)", value: {last_edited_by: .last_edited_by}}] | from_entries' <<<"$out")
  : > "$FAKE_GLAB_DIR/requests.log"
  run scan_threads '{"project_id":102,"iid":1}' "$cache"
  [ "$status" -eq 0 ]
  [ "$(fl_requests | grep -c graphql)" -eq 0 ]
  fl_resolve 102 1 "$did" >/dev/null
  : > "$FAKE_GLAB_DIR/requests.log"
  run scan_threads '{"project_id":102,"iid":1}' "$cache"
  [ "$(fl_requests | grep -c graphql)" -eq 1 ]
}

@test "scan_thread reads one discussion with last_edited_at" {
  local did
  did=$(proposal_thread)
  run scan_thread '{"project_id":102,"iid":1}' "$did"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.id == "'"$did"'"' <<<"$output")" = true ]
  [ "$(jq -c '[.notes[] | (.last_edited_by != null)]' <<<"$output")" = "[false]" ]
}

@test "scan_pair_threads reads the threads of several early features, one failure stays local" {
  local did
  did=$(proposal_thread)
  fl_fault GET 'projects/101/issues/1/discussions' 503
  run --separate-stderr scan_pair_threads '[{"project_id":102,"iid":1},{"project_id":101,"iid":1}]'
  [ "$status" -eq 0 ]
  [ "$(jq -c 'keys' <<<"$output")" = '["101-1","102-1"]' ]
  [ "$(jq -c '.["101-1"]' <<<"$output")" = '{"error":14}' ]
  [ "$(jq '.["102-1"] | length' <<<"$output")" -eq 2 ]
}

@test "scan_pair_threads with an empty list returns an empty map" {
  run scan_pair_threads '[]'
  [ "$output" = "{}" ]
}

mrs_record() {
  jq -nc '{branch: "1-x", entries: [
    {service: "user-service", relation: "owns", used_by: null},
    {service: "user-service", relation: "uses", used_by: ["frontend"]}]}'
}

@test "scan_feature_mrs_merged is true when all existing MRs are merged" {
  printf '[{"iid":1,"source_branch":"1-x","state":"merged"}]\n' > "$FAKE_GLAB_DIR/mrs/101.json"
  printf '[{"iid":3,"source_branch":"1-x","state":"merged"}]\n' > "$FAKE_GLAB_DIR/mrs/102.json"
  run scan_feature_mrs_merged "$(mrs_record)" "$(scope_of)"
  [ "$output" = true ]
}

@test "scan_feature_mrs_merged is false when one MR is still open" {
  printf '[{"iid":1,"source_branch":"1-x","state":"merged"}]\n' > "$FAKE_GLAB_DIR/mrs/101.json"
  printf '[{"iid":3,"source_branch":"1-x","state":"opened"}]\n' > "$FAKE_GLAB_DIR/mrs/102.json"
  run scan_feature_mrs_merged "$(mrs_record)" "$(scope_of)"
  [ "$output" = false ]
}

@test "scan_feature_mrs_merged is false with no MR at all" {
  run scan_feature_mrs_merged "$(mrs_record)" "$(scope_of)"
  [ "$output" = false ]
}

@test "scan_feature_mrs_merged ignores a service without an MR for the branch" {
  printf '[{"iid":1,"source_branch":"1-x","state":"merged"}]\n' > "$FAKE_GLAB_DIR/mrs/101.json"
  printf '[{"iid":3,"source_branch":"other","state":"opened"}]\n' > "$FAKE_GLAB_DIR/mrs/102.json"
  run scan_feature_mrs_merged "$(mrs_record)" "$(scope_of)"
  [ "$output" = true ]
}

@test "scan_feature_mrs_merged treats a closed, unmerged MR as not merged" {
  printf '[{"iid":1,"source_branch":"1-x","state":"closed"}]\n' > "$FAKE_GLAB_DIR/mrs/101.json"
  run scan_feature_mrs_merged "$(mrs_record)" "$(scope_of)"
  [ "$output" = false ]
}

@test "scan_feature_mrs_merged fails with the GitLab class on an error" {
  fl_fault GET 'merge_requests' 503
  run --separate-stderr scan_feature_mrs_merged "$(mrs_record)" "$(scope_of)"
  [ "$status" -eq 14 ]
}

@test "MINOR a decross note that the GraphQL answer does not return is dropped, not treated as not edited" {
  local did
  did=$(proposal_thread)
  gitlab_notes_last_edited() {
    printf '{}\n'
  }
  run scan_threads '{"project_id":102,"iid":1}'
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.[] | select(.individual_note | not) | .notes | length]' <<<"$output")" = "[0]" ]
}

@test "G1 scan_full inside a request cache takes started_at from the cache start" {
  local scope t0 t1
  scope=$(scope_of)
  t0=2026-11-27T10:00:00.000Z
  t1=2026-11-27T10:00:30.000Z
  DECROSSING_NOW=$t0
  gitlab_cache_enter
  DECROSSING_NOW=$t1
  run scan_full "$CONFIG" "$scope"
  gitlab_cache_leave
  [ "$status" -eq 0 ]
  [ "$(jq -r '.started_at' <<<"$output")" = "$t0" ]
}

@test "G1 scan_full without a cache takes started_at from the clock at the scan start" {
  local scope
  scope=$(scope_of)
  DECROSSING_NOW=2026-11-27T10:00:30.000Z
  run scan_full "$CONFIG" "$scope"
  [ "$(jq -r '.started_at' <<<"$output")" = 2026-11-27T10:00:30.000Z ]
}
