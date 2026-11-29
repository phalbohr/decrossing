load 'helpers'

bats_require_minimum_version 1.5.0

setup_file() {
  live_file_setup
}

setup() {
  live_setup
  live_repo A user-service 1-change-user-roles
  live_repo B frontend 1-user-roles-card
  start_watcher A
  start_watcher B
}

teardown() {
  live_teardown
}

R1='user-service / endpoints / PATCH /api/v1/users/{}/roles'

proposal_yaml() {
  cat > "$BATS_TEST_TMPDIR/proposal.yaml" <<YAML
strategy: contract_first
contract: PATCH roles
order: owner first
intent_changes:
  - feature: user-service#1
    add_agreed:
      - { resource: '$R1', owner: user-service#1, consumer: frontend#1 }
  - feature: frontend#1
    add_agreed:
      - { resource: '$R1', owner: user-service#1, consumer: frontend#1 }
YAML
  printf '%s\n' "$BATS_TEST_TMPDIR/proposal.yaml"
}

known_cid() {
  jq -r '.conflicts[0].conflict_id' "$BATS_TEST_TMPDIR/home-$1/features/$(pid_of "$2")-1.json"
}

both_published() {
  publish A user-service#1 user-service-1 >/dev/null
  publish B frontend#1 frontend-1 > "$BATS_TEST_TMPDIR/pubB.out"
  CID=$(known_cid B frontend)
  wait_for A '.features[0].conflicts | length == 1' 120
  wait_for B '.features[0].conflicts | length == 1' 120
}

thread_of() {
  glab api "projects/$(pid_of user-service)/issues/1/discussions?per_page=100" | jq -c '[.[] | select(.individual_note == false)]'
}

@test "AT-01..AT-05 publish, Overlap, thread and Notify created by the second publish" {
  live_time overlap_publish both_published
  [[ $(cat "$BATS_TEST_TMPDIR/pubB.out") == *"conflict conf-"* ]]
  [ "$(thread_of | jq length)" -ge 1 ]
  [ "$(glab api "projects/$(pid_of frontend)/issues/1/notes" | jq '[.[] | select(.body | startswith("<!-- decross:notify"))] | length')" -ge 1 ]
}

@test "AI path: ready, proposal, accept, decisions, apply on both sides" {
  both_published
  run dx A msg ready "$CID"
  [ "$status" -eq 0 ]
  run dx B msg ready "$CID"
  [ "$status" -eq 0 ]
  run dx A msg proposal "$CID" --file "$(proposal_yaml)"
  [ "$status" -eq 0 ]
  run dx B msg accept "$CID"
  [ "$status" -eq 0 ]
  run dx A msg decision "$CID"
  [ "$status" -eq 0 ]
  run dx B msg decision "$CID"
  [ "$status" -eq 0 ]
  run dx A decision apply "$CID"
  [ "$status" -eq 0 ]
  [ "$(tail -1 <<<"$output")" = applied ]
  run dx B decision apply "$CID"
  [ "$status" -eq 0 ]
  [ "$(tail -1 <<<"$output")" = applied ]
  run dx A decision apply "$CID"
  [ "$(tail -1 <<<"$output")" = nothing_to_do ]
  local body
  body=$(glab api "projects/$(pid_of user-service)/issues/1/notes" | jq -r '[.[] | select(.body | startswith("<!-- intent"))][0].body')
  [[ $body == *"user-service#1 / "* || $body == *"agreed"* ]]
}

@test "invalid transitions are refused with exit 3 and write nothing" {
  both_published
  run dx B msg accept "$CID"
  [ "$status" -eq 3 ]
  run dx A msg ready "$CID"
  [ "$status" -eq 0 ]
  run dx A msg proposal "$CID" --file "$(proposal_yaml)"
  [ "$status" -eq 3 ]
}

@test "AT-05 Escalate after Accept leaves the intents unchanged" {
  both_published
  dx A msg ready "$CID" >/dev/null
  dx B msg ready "$CID" >/dev/null
  dx A msg proposal "$CID" --file "$(proposal_yaml)" >/dev/null
  dx B msg accept "$CID" >/dev/null
  local before after
  before=$(glab api "projects/$(pid_of user-service)/issues/1/notes" | jq -c '[.[] | select(.body | startswith("<!-- intent")) | .body]')
  printf 'reason: user rejected\n' > "$BATS_TEST_TMPDIR/esc.yaml"
  run dx B msg escalate "$CID" --file "$BATS_TEST_TMPDIR/esc.yaml"
  [ "$status" -eq 0 ]
  after=$(glab api "projects/$(pid_of user-service)/issues/1/notes" | jq -c '[.[] | select(.body | startswith("<!-- intent")) | .body]')
  [ "$before" = "$after" ]
  run dx A msg proposal "$CID" --file "$(proposal_yaml)"
  [ "$status" -eq 3 ]
}

@test "AT-20 stale Proposal: an intent change makes Accept refused until a new Proposal" {
  both_published
  dx A msg ready "$CID" >/dev/null
  dx B msg ready "$CID" >/dev/null
  dx A msg proposal "$CID" --file "$(proposal_yaml)" >/dev/null
  cat "$REPO_ROOT/tests/fixtures/intents/user-service-1.yaml" > "$BATS_TEST_TMPDIR/us-new.yaml"
  printf '        - GET /api/v1/users\n' >> "$BATS_TEST_TMPDIR/us-new.yaml"
  run dx A intent publish --issue user-service#1 --file "$BATS_TEST_TMPDIR/us-new.yaml"
  [ "$status" -eq 0 ]
  run dx B msg accept "$CID"
  [ "$status" -eq 3 ]
  run dx A msg proposal "$CID" --file "$(proposal_yaml)"
  [ "$status" -eq 0 ]
}

@test "AT-35 manual path: Escalate, first Decision, second Decision, apply" {
  both_published
  printf 'reason: talk\n' > "$BATS_TEST_TMPDIR/esc.yaml"
  dx A msg escalate "$CID" --file "$BATS_TEST_TMPDIR/esc.yaml" >/dev/null
  cat > "$BATS_TEST_TMPDIR/manual.yaml" <<YAML
resolution: agreed on a call
intent_changes:
  - feature: frontend#1
    add_agreed:
      - { resource: '$R1', owner: user-service#1, consumer: frontend#1 }
  - feature: user-service#1
    add_agreed:
      - { resource: '$R1', owner: user-service#1, consumer: frontend#1 }
YAML
  run dx A msg decision "$CID" --file "$BATS_TEST_TMPDIR/manual.yaml"
  [ "$status" -eq 0 ]
  run dx B msg decision "$CID"
  [ "$status" -eq 0 ]
  run dx B decision apply "$CID"
  [ "$status" -eq 0 ]
}

@test "AT-04a resolving and reopening the thread leaves the protocol messages valid" {
  both_published
  dx A msg ready "$CID" >/dev/null
  dx B msg ready "$CID" >/dev/null
  dx A msg proposal "$CID" --file "$(proposal_yaml)" >/dev/null
  local did
  did=$(thread_of | jq -r '.[0].id')
  glab api -X PUT "projects/$(pid_of user-service)/issues/1/discussions/$did?resolved=true" >/dev/null
  glab api -X PUT "projects/$(pid_of user-service)/issues/1/discussions/$did?resolved=false" >/dev/null
  run dx B msg accept "$CID"
  [ "$status" -eq 0 ]
  run dx A msg decision "$CID"
  [ "$status" -eq 0 ]
}
