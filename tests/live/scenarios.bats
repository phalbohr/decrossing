load 'helpers'

bats_require_minimum_version 1.5.0

setup_file() {
  live_file_setup
}

setup() {
  live_setup
}

teardown() {
  live_teardown
}

hook_pre() {
  local name=$1 input=$2
  (
    export DECROSSING_HOME=$BATS_TEST_TMPDIR/home-$name DECROSSING_SESSION_ID=$name
    printf '%s' "$input" | "$REPO_ROOT/bin/decrossing" hook pre-tool-use
  )
}

edit_json() {
  jq -nc --arg s "$1" --arg c "$2" --arg f "$3" '{session_id: $s, cwd: $c, tool_name: "Edit", tool_input: {file_path: $f}}'
}

bash_json() {
  jq -nc --arg s "$1" --arg c "$2" --arg m "$3" '{session_id: $s, cwd: $c, tool_name: "Bash", tool_input: {command: $m}}'
}

check_json() {
  dx "$1" check 2>/dev/null || true
}

@test "AT-11 three participants: pairwise Conflicts, uses+uses is no Overlap" {
  live_repo A user-service 1-change-user-roles
  live_repo B frontend 1-user-roles-card
  live_repo C frontend 3-bulk-roles
  fake_watcher A
  fake_watcher B
  fake_watcher C
  publish A user-service#1 user-service-1 >/dev/null
  publish B frontend#1 frontend-1 >/dev/null
  publish C frontend#3 frontend-3 >/dev/null
  [ "$(check_json A | jq '.features[0].conflicts | length')" -eq 2 ]
  [ "$(check_json B | jq '.features[0].conflicts | map(.with_ref) | join(",")')" = '"user-service#1"' ]
  [ "$(check_json C | jq '.features[0].conflicts | map(.with_ref) | join(",")')" = '"user-service#1"' ]
}

@test "AT-15 umbrella: root on develop, submodule on the feature branch; the feature is found" {
  local root=$BATS_TEST_TMPDIR/umb src=$BATS_TEST_TMPDIR/src-us
  git init -q "$src"
  git -C "$src" -c user.name=t -c user.email=t@e.i commit -q --allow-empty -m i
  git init -q "$root"
  git -C "$root" -c user.name=t -c user.email=t@e.i commit -q --allow-empty -m i
  git -C "$root" checkout -q -B develop
  git -C "$root" remote add origin "https://gitlab.com/$DECROSSING_SANDBOX_GROUP/umbrella.git"
  git -C "$root" -c protocol.file.allow=always submodule add -q "$src" user-service
  git -C "$root/user-service" checkout -q -B 2-user-item-history
  git -C "$root/user-service" remote set-url origin "https://gitlab.com/$DECROSSING_SANDBOX_GROUP/user-service.git"
  LIVE_CWD[U]=$root
  fake_watcher U
  run dx U intent publish --issue user-service#2 --branch 2-user-item-history --file "$REPO_ROOT/tests/fixtures/intents/user-service-2.yaml"
  [ "$status" -eq 0 ]
  local out
  out=$(check_json U)
  [ "$(jq -r '[.features[] | select(.ref == "user-service#2") | .intent] | .[0]' <<<"$out")" = published ]
  [ "$(jq -r '[.repos[] | select(.branch == "develop") | .feature] | .[0]' <<<"$out")" = null ]
}

@test "AT-16 a feature in a project of another group conflicts with a group project" {
  printf 'scope:\n  groups: []\n  projects:\n    - %s/user-service\n    - %s/other-group/landing\n  exclude: []\n' "$DECROSSING_SANDBOX_GROUP" "$DECROSSING_SANDBOX_GROUP" > "$DECROSSING_TEAM_CONFIG"
  live_repo A user-service 1-change-user-roles
  live_repo L landing 1-landing-copy
  sed -i.bak 's#/user-service.git#/other-group/landing.git#' "${LIVE_CWD[L]}/.git/config"
  git -C "${LIVE_CWD[L]}" remote set-url origin "https://gitlab.com/$DECROSSING_SANDBOX_GROUP/other-group/landing.git"
  fake_watcher A
  fake_watcher L
  cat > "$BATS_TEST_TMPDIR/landing.yaml" <<'YAML'
services:
  user-service:
    endpoints:
      uses:
        - resource: PATCH /api/v1/users/{id}/roles
          used_by: [landing]
YAML
  publish A user-service#1 user-service-1 >/dev/null
  run dx L intent publish --issue landing#1 --file "$BATS_TEST_TMPDIR/landing.yaml"
  [ "$status" -eq 0 ]
  [[ $output == *"with user-service#1"* ]]
}

@test "AT-17 no access to a Scope source: no_access and the push is denied" {
  printf 'scope:\n  groups:\n    - %s\n  projects:\n    - %s/does-not-exist\n  exclude: []\n' "$DECROSSING_SANDBOX_GROUP" "$DECROSSING_SANDBOX_GROUP" > "$DECROSSING_TEAM_CONFIG"
  live_repo B frontend 1-user-roles-card
  run dx B check
  [ "$(jq -r '.connection.status' <<<"$output")" = no_access ]
  run hook_pre B "$(bash_json B "${LIVE_CWD[B]}" 'git push')"
  [[ $output == *'"permissionDecision":"deny"'* ]]
}

@test "AT-09 AT-21 offline: Known conflicts still deny, push waits" {
  live_repo A user-service 1-change-user-roles
  live_repo B frontend 1-user-roles-card
  fake_watcher A
  fake_watcher B
  publish A user-service#1 user-service-1 >/dev/null
  publish B frontend#1 frontend-1 >/dev/null
  export DECROSSING_GITLAB_HOST=nonexistent-host.invalid
  local out
  out=$(check_json B || true)
  [ "$(jq -r '.connection.status' <<<"$out")" = offline ]
  [ "$(jq -r '.features[0].conflicts[0].source' <<<"$out")" = known_file ]
  run hook_pre B "$(edit_json B "${LIVE_CWD[B]}" "${LIVE_CWD[B]}/src/a.vue")"
  [[ $output == *'"permissionDecision":"deny"'* && $output == *"conflict with user-service#1"* ]]
  run hook_pre B "$(bash_json B "${LIVE_CWD[B]}" 'git push')"
  [[ $output == *'"permissionDecision":"deny"'* ]]
}

@test "hook live: Edit is denied in both repositories of the Conflict; UserPromptSubmit shows the notice; timings" {
  live_repo A user-service 1-change-user-roles
  live_repo B frontend 1-user-roles-card
  start_watcher A
  start_watcher B
  publish A user-service#1 user-service-1 >/dev/null
  publish B frontend#1 frontend-1 >/dev/null
  wait_for B '.features[0].conflicts | length == 1 and .notices.unread > 0' 120 || wait_for B '.features[0].conflicts | length == 1' 120
  run hook_pre B "$(edit_json B "${LIVE_CWD[B]}" "${LIVE_CWD[B]}/src/a.vue")"
  [[ $output == *'"permissionDecision":"deny"'* ]]
  run hook_pre A "$(edit_json A "${LIVE_CWD[A]}" "${LIVE_CWD[A]}/src/B.java")"
  [[ $output == *'"permissionDecision":"deny"'* ]]
  wait_for B '.notices.unread > 0' 60
  run bash -c 'printf "%s" "$1" | DECROSSING_HOME="$2" "$3/bin/decrossing" hook user-prompt-submit' _ '{"session_id":"B"}' "$BATS_TEST_TMPDIR/home-B" "$REPO_ROOT"
  [[ $output == *"unread notices"* ]]
  live_time hook_edit hook_pre B "$(edit_json B "${LIVE_CWD[B]}" "${LIVE_CWD[B]}/src/a.vue")"
  live_time full_scan dx B check
  live_time push_check hook_pre B "$(bash_json B "${LIVE_CWD[B]}" 'git push')"
}

@test "AT-08 restart recovery: a killed watcher is replaced and restores the Conflict and Pending action" {
  live_repo A user-service 1-change-user-roles
  live_repo B frontend 1-user-roles-card
  start_watcher A
  start_watcher B
  publish A user-service#1 user-service-1 >/dev/null
  publish B frontend#1 frontend-1 >/dev/null
  wait_for A '.features[0].conflicts | length == 1' 120
  wait_for B '.features[0].conflicts | length == 1' 120
  local cid
  cid=$(conflict_key_of B)
  dx A msg ready "$cid" >/dev/null
  dx B msg ready "$cid" >/dev/null
  cat > "$BATS_TEST_TMPDIR/p.yaml" <<'YAML'
strategy: defer
contract: c
intent_changes: []
YAML
  dx A msg proposal "$cid" --file "$BATS_TEST_TMPDIR/p.yaml" >/dev/null
  wait_for B '.features[0].conflicts[0].thread_state == "proposed"' 90
  local wpid
  wpid=$(jq -r .pid "$BATS_TEST_TMPDIR/home-B/run/B.json")
  kill -9 "$wpid"
  sleep 1
  run dx B unlock frontend#1
  [ "$status" -eq 0 ]
  rm -f "$BATS_TEST_TMPDIR/home-B/state/B.json" "$BATS_TEST_TMPDIR/home-B/run/B.json"
  start_watcher B
  wait_for B '.features[0].conflicts[0] | .thread_state == "proposed" and .pending == "reply"' 120
  [ "$(jq -r '.features[0].lock' "$BATS_TEST_TMPDIR/home-B/state/B.json")" = owner ]
}
