load '../helpers/common'
load '../fixtures/scan/helpers'
load '../fixtures/hook/helpers'
bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  seed_test_task
  load_lib config gitlab compare intent scan lock protocol state negotiate check inbox commands
  export DX_REQUEST_TIMEOUT_S=5
  FRONTEND_INTENT="$REPO_ROOT/tests/fixtures/intents/frontend-1.yaml"
}

frontend_repo() {
  make_repo "$BATS_TEST_TMPDIR/fe" sandbox/services/frontend 1-user-roles-card
  cd "$BATS_TEST_TMPDIR/fe" || return 1
}

watcher_up() {
  mkdir -p "$DECROSSING_HOME/run"
  printf '{"pid": %s}\n' "$$" > "$DECROSSING_HOME/run/s1.json"
}

posted_notes() {
  grep -c '^POST projects/[0-9]*/issues/[0-9]*/notes$' "$FAKE_GLAB_DIR/requests.log" || true
}

active_authors() {
  local notes
  notes=$(gitlab_notes "$1" "$2")
  scan_issue_intents "{\"project_id\":$1,\"iid\":$2}" frontend "$(gitlab_issue "$1" "$2")" "$notes" "$(config_load s1)" \
    | jq -r '[.records[] | select(.status == "active") | .author.id] | map(tostring) | join(",")'
}

@test "AT-28 first publish without --issue exits 6 and writes no note, even when the branch number matches an issue" {
  frontend_repo
  watcher_up
  run cmd_intent_publish --file "$FRONTEND_INTENT"
  [ "$status" -eq 6 ]
  [[ $output == *"pass --issue"* ]]
  [ "$(posted_notes)" -eq 0 ]
}

@test "AT-37 publish with --issue takes the Feature lock before writing the note" {
  frontend_repo
  run cmd_intent_publish --issue frontend#1 --file "$FRONTEND_INTENT"
  [ "$status" -eq 4 ]
  [ "$(posted_notes)" -eq 0 ]
  [ ! -d "$DECROSSING_HOME/features/102-1.lock" ]
}

@test "AT-37 publish with --issue under a live watcher writes the note and leaves the Feature lock with the session" {
  frontend_repo
  watcher_up
  run cmd_intent_publish --issue frontend#1 --file "$FRONTEND_INTENT"
  [ "$status" -eq 0 ]
  [[ $output == *"ref: frontend#1"* ]]
  [ "$(posted_notes)" -eq 1 ]
  [ "$(jq -r '.session_id' "$DECROSSING_HOME/features/102-1.lock/owner.json")" = s1 ]
}

@test "AT-25 feature transfer: the new author is refused until the old author releases, then one active intent remains" {
  frontend_repo
  watcher_up
  run cmd_intent_publish --issue frontend#1 --file "$FRONTEND_INTENT"
  [ "$status" -eq 0 ]
  export FAKE_GLAB_USER=78
  run cmd_intent_publish --issue frontend#1 --file "$FRONTEND_INTENT"
  [ "$status" -eq 6 ]
  [[ $output == *"dev-a must release first"* ]]
  [ "$(posted_notes)" -eq 1 ]
  export FAKE_GLAB_USER=77
  run cmd_release frontend#1
  [ "$status" -eq 0 ]
  export FAKE_GLAB_USER=78
  run cmd_intent_publish --issue frontend#1 --file "$FRONTEND_INTENT"
  [ "$status" -eq 0 ]
  [ "$(active_authors 102 1)" = 78 ]
}

@test "unlock of a feature without a Feature lock exits 1" {
  run cmd_unlock frontend#1
  [ "$status" -eq 1 ]
}

path_without() {
  local tool dir out="$BATS_TEST_TMPDIR/path-without-$1"
  mkdir -p "$out"
  for dir in /usr/bin /bin /usr/local/bin /opt/homebrew/bin; do
    [[ -d $dir ]] || continue
    for tool in "$dir"/*; do
      if [[ -x $tool && ${tool##*/} != "$1" && ! -e $out/${tool##*/} ]]; then
        ln -s "$tool" "$out/${tool##*/}"
      fi
    done
  done
  printf '%s\n' "$out"
}

@test "hook pre-tool-use without jq on PATH denies an edit on a feature branch" {
  local tools payload fe
  make_repo "$BATS_TEST_TMPDIR/nojq-fe" sandbox/services/frontend 1-user-roles-card
  fe=$(cd "$BATS_TEST_TMPDIR/nojq-fe" && pwd -P)
  payload=$(edit_input s1 "$fe" "$fe/src/a.vue")
  tools=$(path_without jq)
  run env -i PATH="$tools" "$BASH" -c 'command -v jq'
  [ "$status" -ne 0 ]
  run env -i PATH="$tools" DECROSSING_HOME="$DECROSSING_HOME" "$BASH" -c 'printf "%s" "$1" | "$2" "$3" hook pre-tool-use' _ "$payload" "$BASH" "$REPO_ROOT/bin/decrossing"
  [ "$status" -eq 0 ]
  [[ $output == *'"permissionDecision":"deny"'* ]]
}

@test "hook user-prompt-submit without jq on PATH stays silent" {
  local tools
  tools=$(path_without jq)
  run env -i PATH="$tools" DECROSSING_HOME="$DECROSSING_HOME" "$BASH" -c 'printf "{}" | "$1" "$2" hook user-prompt-submit' _ "$BASH" "$REPO_ROOT/bin/decrossing"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

conflict_state() {
  jq -nc --arg w "$1" --arg s "$2" '{
    format: 1, session_id: "s1", written_at: $w, connection: {status: $s}, notices: {unread: 0},
    repos: [], actions: [],
    features: [{feature: {project_id: 102, iid: 1}, ref: "frontend#1", branch: "1-user-roles-card", conflicts: [{
      conflict_id: "conf-test", with_ref: "user-service#1", with: {project_id: 101, iid: 1},
      early: {project_id: 101, iid: 1}, late: {project_id: 102, iid: 1},
      resources: ["user-service / endpoints / PATCH /api/v1/users/{}/roles"], thread: null,
      thread_state: "none", pending: "wait"}]}]}' | state_write s1
}

@test "conflicts show uses a fresh online state.json and asks GitLab nothing" {
  conflict_state 2026-11-27T10:00:00.000Z online
  run cmd_conflicts_show
  [ "$status" -eq 0 ]
  [[ $output == *"conflict conf-test"* ]]
  [ ! -s "$FAKE_GLAB_DIR/requests.log" ]
}

@test "conflicts show runs check_once when state.json is older than state_max_age_s" {
  cd "$BATS_TEST_TMPDIR" || return 1
  conflict_state 2026-11-27T09:00:00.000Z online
  run cmd_conflicts_show
  [ "$status" -eq 0 ]
  [[ $output != *"conf-test"* ]]
  [[ $output == *"conflicts: none"* ]]
  [ -s "$FAKE_GLAB_DIR/requests.log" ]
}

@test "bin under bash 3.2 re-executes with Homebrew bash and gives the normal result" {
  [[ -x /opt/homebrew/bin/bash ]] || skip "no Homebrew bash"
  local payload='{"session_id":"s1","cwd":"/tmp","tool_name":"Edit","tool_input":{"file_path":"/tmp/x"}}'
  run env -i PATH=/usr/bin:/bin DECROSSING_HOME="$DECROSSING_HOME" /bin/bash -c 'printf "%s" "$1" | /bin/bash "$2" hook pre-tool-use' _ "$payload" "$REPO_ROOT/bin/decrossing"
  [ "$status" -eq 0 ]
  [[ $output != *"bash 4.4 or newer required"* ]]
  [[ $output != *"internal error"* ]]
}

@test "bin under bash 3.2 with the re-exec flag already set does not re-exec and uses reduced mode" {
  make_repo "$BATS_TEST_TMPDIR/guard" sandbox/services/frontend 1-user-roles-card
  local fe payload
  fe=$(cd "$BATS_TEST_TMPDIR/guard" && pwd -P)
  payload=$(jq -nc --arg c "$fe" --arg f "$fe/src/a.vue" '{session_id: "s1", cwd: $c, tool_name: "Edit", tool_input: {file_path: $f}}')
  run env -i PATH=/usr/bin:/bin DECROSSING_REEXEC=1 DECROSSING_HOME="$DECROSSING_HOME" /bin/bash -c 'printf "%s" "$1" | /bin/bash "$2" hook pre-tool-use' _ "$payload" "$REPO_ROOT/bin/decrossing"
  [ "$status" -eq 0 ]
  [[ $output == *'"permissionDecision":"deny"'* ]]
  [[ $output == *'reduced mode (bash 4.4 or newer not found)'* ]]
}

@test "bin hook pre-tool-use in a free repository is silent" {
  local free="$BATS_TEST_TMPDIR/free"
  make_repo "$free" sandbox/services/frontend main
  free=$(cd "$free" && pwd -P)
  hs_init s1
  hook_run "$(edit_input s1 "$free" "$free/src/a.vue")"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "bin hook pre-tool-use in a blocked repository denies the edit" {
  local fe
  fe=$(blocked_repo "$BATS_TEST_TMPDIR/fe-blocked")
  hook_run "$(edit_input s1 "$fe" "$fe/src/a.vue")"
  [ "$status" -eq 0 ]
  [[ $output == *'"permissionDecision":"deny"'* ]]
  [[ $output == *'conflict with user-service#1'* ]]
}

@test "bin clears the re-exec flag once the bash version is accepted" {
  local stub="$BATS_TEST_TMPDIR/glab-stub" seen="$BATS_TEST_TMPDIR/seen"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${DECROSSING_REEXEC-unset}" > "%s"\nexit 1\n' "$seen" > "$stub"
  chmod +x "$stub"
  run env DECROSSING_GLAB="$stub" DECROSSING_REEXEC=1 "$BASH" "$REPO_ROOT/bin/decrossing" unlock frontend#1
  [ "$(cat "$seen")" = unset ]
}
