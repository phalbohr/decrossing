load '../helpers/common'
load '../fixtures/scan/helpers'
load '../fixtures/hook/helpers'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  seed_test_task
  FE="$BATS_TEST_TMPDIR/fe"
  make_repo "$FE" sandbox/services/frontend 1-user-roles-card
  FE=$(cd "$FE" && pwd -P)
}

denied() {
  [ "$status" -eq 0 ]
  [[ $output == *'"permissionDecision":"deny"'* ]]
  [[ $output == *"$1"* ]]
}

silent() {
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

publish_pair() {
  load_lib config gitlab compare intent scan
  publish_intent 101 1 user-service-1 77
  publish_intent 102 1 frontend-1 77
}

stub_hook() {
  local result=$1 input=$2
  printf '%s\n' "$result" > "$BATS_TEST_TMPDIR/check.out"
  run env CHECK_OUT="$BATS_TEST_TMPDIR/check.out" "$(command -v bash)" -c '
    for m in core codec config gitlab scan compare intent lock protocol state negotiate check hook; do source "$1/lib/$m.sh"; done
    check_once() { printf "%s\n" "$*" >> "$CHECK_OUT.log"; cat "$CHECK_OUT"; }
    printf "%s" "$2" | hook_pre_tool_use' _ "$REPO_ROOT" "$input"
}

check_result() {
  local status=${1:-online} complete=${2:-true} intent=${3:-published} conflicts=${4:-'[]'} extra=${5:-'{}'}
  jq -nc --arg s "$status" --argjson c "$complete" --arg i "$intent" --argjson cf "$conflicts" --arg p "$FE" --argjson x "$extra" --arg now "$DECROSSING_NOW" '{
    format: 1, session_id: "s1", written_at: $now, config: {paused: false, scope_empty: false, hook_mode: "deny", push_check: true, branch_pattern: "^(?:[\\w-]+/)?(\\d+)-", state_max_age_s: 30, hook_fallback_min_interval_s: 10, bash_allow: []},
    connection: {status: $s, last_full_scan_complete: $c, scan_errors: [{source: "x", request: "y", error: 14}], broken_intents: []},
    repos: [{path: $p, project_id: 102, service: "frontend", in_scope: true, branch: "1-user-roles-card", branch_iid: 1}],
    features: [({feature: {project_id: 102, iid: 1}, ref: "frontend#1", repos: [$p], intent: $i, ref_hint: "frontend#1", conflicts: $cf,
      intent_version: {note_id: 1, updated_at: "t"}, checked_intent: {note_id: 1, updated_at: "t"}, never_checked: false} * $x)], actions: []}'
}

one_conflict() {
  jq -nc '[{conflict_id: "conf-8a41c09e7d2b", with_ref: "user-service#1", with_author: "Dev B", with_branch: "1-x", blocked_services: ["user-service"], resources: ["r"], entries: [], pending: "reply"}]'
}

@test "fallback: no state, no watcher; the hook runs the check, writes hook.json and passes a clean feature" {
  publish_pair
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  denied 'conflict with user-service#1'
  [ -f "$DECROSSING_HOME/state/s1.hook.json" ]
  [ "$(jq -r '.features[0].never_checked' "$DECROSSING_HOME/state/s1.hook.json")" = false ]
}

@test "fallback with a clean feature is silent and clears never_checked in hook.json without a watcher (RV-09)" {
  load_lib config gitlab compare intent scan
  publish_intent 102 1 frontend-1 77
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  silent
  [ "$(jq -r '.features[0] | [.ref, .never_checked] | map(tostring) | join(",")' "$DECROSSING_HOME/state/s1.hook.json")" = "frontend#1,false" ]
}

@test "a second call within the freshness window reuses hook.json and sends no request" {
  load_lib config gitlab compare intent scan
  publish_intent 102 1 frontend-1 77
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  : > "$FAKE_GLAB_DIR/requests.log"
  hook_run "$(edit_input s1 "$FE" "$FE/src/b.vue")"
  silent
  [ ! -s "$FAKE_GLAB_DIR/requests.log" ]
}

@test "a stale hook.json inside the minimum interval gives the retry reason" {
  load_lib config gitlab compare intent scan
  publish_intent 102 1 frontend-1 77
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  rm -f "$DECROSSING_HOME/state/s1.hook.json"
  DECROSSING_NOW=2026-11-27T10:00:05.000Z hook_run "$(edit_input s1 "$FE" "$FE/src/b.vue")"
  denied 'decrossing: feature check is running; retry in a few seconds'
  DECROSSING_NOW=2026-11-27T10:00:40.000Z hook_run "$(edit_input s1 "$FE" "$FE/src/b.vue")"
  silent
}

@test "AT-10 after a branch switch the old feature's state is not used and the fallback check runs" {
  publish_pair
  hs_init s1
  hs_repo s1 "$FE" 2-old-branch frontend true 2
  hs_feature s1 "$FE" frontend#2 published
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  denied 'conflict with user-service#1'
  [ -f "$DECROSSING_HOME/state/s1.hook.json" ]
}

@test "AT-09 offline fallback: the Known conflicts file still denies" {
  mkdir -p "$DECROSSING_HOME/features"
  jq -nc '{format: 1, feature: {project_id: 102, iid: 1}, ref: "frontend#1", branch: "1-user-roles-card", services: ["frontend"],
    repo_remotes: [{remote_path: "sandbox/services/frontend", project_id: 102, service: "frontend"}], last_success_check_at: "2026-11-27T09:00:00.000Z",
    checked_intent: {note_id: 1, updated_at: "t"}, publishing: null,
    conflicts: [{conflict_id: "conf-aaaaaaaaaaaa", with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"], thread: null, found_at: "t", source: "full"}]}' > "$DECROSSING_HOME/features/102-1.json"
  fl_fault GET '.*' offline
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  denied 'conflict with user-service#1'
}

@test "RV-05 offline, repository not in the Scope snapshot and no Known conflicts file: denied with cannot check offline" {
  fl_fault GET '.*' offline
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  denied 'decrossing: cannot check'
  [[ $output == *'offline (repository not seen online on this computer); edits wait for GitLab'* ]]
}

@test "RV-05 offline, repository in the Scope snapshot and a Known conflicts file found by remote and branch: the conflict denies" {
  load_lib config scan state
  printf '{"projects":[{"id":102,"name":"frontend","path":"sandbox/services/frontend"}],"sources":[]}\n' | state_scope_write
  mkdir -p "$DECROSSING_HOME/features"
  jq -nc '{format: 1, feature: {project_id: 102, iid: 1}, ref: "frontend#1", branch: "1-user-roles-card", services: ["frontend"],
    repo_remotes: [{remote_path: "sandbox/services/frontend", project_id: 102, service: "frontend"}], last_success_check_at: "2026-11-27T09:00:00.000Z",
    checked_intent: {note_id: 1, updated_at: "t"}, publishing: null,
    conflicts: [{conflict_id: "conf-aaaaaaaaaaaa", with: {project_id: 101, iid: 1}, with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"], thread: null, found_at: "t", source: "full"}]}' > "$DECROSSING_HOME/features/102-1.json"
  fl_fault GET '.*' offline
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  denied 'conflict with user-service#1'
}

@test "offline with a feature repository that was never checked is denied" {
  fl_fault GET '.*' offline
  printf '{"projects":[{"id":102,"name":"frontend","path":"sandbox/services/frontend"}],"sources":[]}\n' > "$DECROSSING_HOME/scope.json" 2>/dev/null || {
    mkdir -p "$DECROSSING_HOME"
    printf '{"projects":[{"id":102,"name":"frontend","path":"sandbox/services/frontend"}],"sources":[]}\n' > "$DECROSSING_HOME/scope.json"
  }
  hook_run "$(edit_input s1 "$FE" "$FE/src/a.vue")"
  denied 'cannot check branch 1-user-roles-card offline; edits wait for GitLab'
}

@test "real push: a clean feature passes after a fresh scan" {
  load_lib config gitlab compare intent scan
  publish_intent 102 1 frontend-1 77
  hook_run "$(bash_input s1 "$FE" 'git push origin HEAD')"
  silent
  [ -f "$DECROSSING_HOME/state/s1.hook.json" ]
}

@test "real push: a conflict denies and the Full scan result lists it" {
  publish_pair
  hook_run "$(bash_input s1 "$FE" 'git push')"
  denied 'conflict with user-service#1'
}

@test "real push: no intent gives the publish hint" {
  hook_run "$(bash_input s1 "$FE" 'git push')"
  denied 'decrossing: publish the intent first: decrossing intent publish --issue frontend#1'
}

@test "AT-17 real push: a 403 on a Scope source denies the push" {
  load_lib config gitlab compare intent scan
  publish_intent 102 1 frontend-1 77
  fl_fault GET '^groups/.*/issues' 403
  hook_run "$(bash_input s1 "$FE" 'git push')"
  denied 'GitLab unavailable (no_access), check not done; push waits'
}

@test "AT-09 real push: offline denies the push (repository seen online before)" {
  mkdir -p "$DECROSSING_HOME"
  printf '{"projects":[{"id":102,"name":"frontend","path":"sandbox/services/frontend"}],"sources":[]}\n' > "$DECROSSING_HOME/scope.json"
  fl_fault GET '.*' offline
  hook_run "$(bash_input s1 "$FE" 'git push')"
  denied 'GitLab unavailable (offline), check not done; push waits'
}

@test "offline push from a repository that was never seen online is denied with the offline text" {
  fl_fault GET '.*' offline
  hook_run "$(bash_input s1 "$FE" 'git push')"
  denied 'offline (repository not seen online on this computer); push waits for GitLab'
}

@test "a push check does not write state.json or the Known conflicts file" {
  load_lib config gitlab compare intent scan
  publish_intent 102 1 frontend-1 77
  hook_run "$(bash_input s1 "$FE" 'git push')"
  [ ! -f "$DECROSSING_HOME/state/s1.json" ]
  [ -z "$(ls "$DECROSSING_HOME/features" 2>/dev/null | grep -v lock || true)" ]
}

@test "push rows: no active intent, ambiguous intents" {
  stub_hook "$(check_result online true missing)" "$(bash_input s1 "$FE" 'git push')"
  denied 'publish the intent first: decrossing intent publish --issue frontend#1'
  stub_hook "$(check_result online true ambiguous '[]' '{"ambiguous_refs":["a#1","b#2"]}')" "$(bash_input s1 "$FE" 'git push')"
  denied 'two active intents match branch 1-user-roles-card: a#1, b#2'
}

@test "push rows: connection not online and an incomplete scan" {
  stub_hook "$(check_result offline true)" "$(bash_input s1 "$FE" 'git push')"
  denied 'GitLab unavailable (offline), check not done; push waits'
  stub_hook "$(check_result online false)" "$(bash_input s1 "$FE" 'git push')"
  denied 'full scan incomplete (1 errors), push denied'
}

@test "push rows: an incomplete scan names the broken intent and its author" {
  stub_hook "$(check_result online false published '[]' '{}' | jq -c '.connection.broken_intents = [{ref: "frontend#2", note_ids: [1], authors: ["Dev A"], reason: "invalid_yaml"}]')" "$(bash_input s1 "$FE" 'git push')"
  denied 'full scan incomplete (1 errors, broken intent: frontend#2 by Dev A), push denied'
}

@test "AT-14 push: a Conflict only in another service of the feature still denies" {
  stub_hook "$(check_result online true published "$(one_conflict)")" "$(bash_input s1 "$FE" 'git push')"
  denied 'conflict with user-service#1'
}

@test "push rows: a clean fresh scan is silent; the check is called with --fresh --repo" {
  stub_hook "$(check_result)" "$(bash_input s1 "$FE" 'git push')"
  silent
  grep -q -- '--fresh --repo' "$BATS_TEST_TMPDIR/check.out.log"
  [ -f "$DECROSSING_HOME/state/s1.hook.json" ]
}

@test "push in a repository outside the Scope or on a branch without a number is silent" {
  git -C "$FE" checkout -q -b develop
  stub_hook "$(check_result)" "$(bash_input s1 "$FE" 'git push')"
  silent
  git -C "$FE" checkout -q 1-user-roles-card
  stub_hook "$(check_result | jq -c '.repos[0].in_scope = false')" "$(bash_input s1 "$FE" 'git push')"
  silent
}

@test "push with an unknown target is always denied, also without features" {
  local cmd
  for cmd in 'cd $X && git push' 'git -C $X push' 'eval "git push"' 'bash -c "git push"' 'sh -c "git push origin"' 'echo $(git push)' 'glab -R $R mr create'; do
    stub_hook "$(check_result)" "$(bash_input s1 "$FE" "$cmd")"
    denied 'decrossing: cannot find the target repository of the push; run it from the repository directory'
  done
}

@test "a push in the middle of a compound command goes to the push check" {
  stub_hook "$(check_result online true published "$(one_conflict)")" "$(bash_input s1 "$FE" 'decrossing status && git push')"
  denied 'conflict with user-service#1'
  stub_hook "$(check_result online true published "$(one_conflict)")" "$(bash_input s1 "$FE" 'ls | git push')"
  denied 'conflict with user-service#1'
}

@test "merge request creation and the merge request API are push checks" {
  local cmd
  for cmd in 'glab mr create --fill' 'glab mr new' 'glab api projects/1/merge_requests -X POST' 'glab api projects/1/merge_requests -f title=x'; do
    stub_hook "$(check_result online true published "$(one_conflict)")" "$(bash_input s1 "$FE" "$cmd")"
    denied 'conflict with user-service#1'
  done
  stub_hook "$(check_result online true published "$(one_conflict)")" "$(bash_input s1 "$FE" 'glab api projects/1/merge_requests')"
  silent
}

@test "push_check false skips the push rows and continues with the repository check" {
  hs_init s1 '{"config": {"push_check": false}}'
  hs_repo s1 "$FE" 1-user-roles-card frontend true 1
  hs_feature s1 "$FE" frontend#1 published
  hook_run "$(bash_input s1 "$FE" 'git push')"
  silent
  hs_conflict s1 user-service#1
  hook_run "$(bash_input s1 "$FE" 'git push')"
  denied 'conflict with user-service#1'
}

@test "hook_mode warn turns a push deny into a warning" {
  hs_init s1 '{"config": {"hook_mode": "warn"}}'
  stub_hook "$(check_result online true published "$(one_conflict)")" "$(bash_input s1 "$FE" 'git push')"
  [ "$status" -eq 0 ]
  [[ $output == *'"systemMessage":"decrossing (warn mode) would deny:'* ]]
}

@test "a paused session lets a push through" {
  hs_init s1 '{"config": {"paused": true}, "paused": true}'
  hook_run "$(bash_input s1 "$FE" 'git push')"
  silent
}

@test "wrapped and flagged git push forms are push checks" {
  local cmd
  for cmd in 'git --no-pager push' 'git --git-dir=.git push' 'sudo git push' 'command git push' 'nohup git push origin main' 'git -C . -c a=b push --force' 'glab --repo x mr create'; do
    stub_hook "$(check_result online true published "$(one_conflict)")" "$(bash_input s1 "$FE" "$cmd")"
    denied 'conflict with user-service#1'
  done
}

@test "MAJOR 5 a repository outside the Scope on a numbered branch is silent without a scan" {
  mkdir -p "$DECROSSING_HOME"
  printf '{"projects":[{"id":102,"name":"frontend","path":"sandbox/services/frontend"}],"sources":[]}\n' > "$DECROSSING_HOME/scope.json"
  local other="$BATS_TEST_TMPDIR/other"
  make_repo "$other" elsewhere/unrelated 7-other-thing
  other=$(cd "$other" && pwd -P)
  : > "$FAKE_GLAB_DIR/requests.log"
  hook_run "$(edit_input s1 "$other" "$other/a.txt")"
  silent
  hook_run "$(edit_input s1 "$other" "$other/b.txt")"
  silent
  [ ! -s "$FAKE_GLAB_DIR/requests.log" ]
  [ ! -f "$DECROSSING_HOME/state/s1.hook.json" ]
}

@test "MINOR a push whose repository is missing from the check result is denied" {
  stub_hook "$(check_result | jq -c '.repos = []')" "$(bash_input s1 "$FE" 'git push')"
  denied 'cannot find the target repository of the push'
}

lazy_run() {
  local input=$1
  run "$(command -v bash)" -c 'for m in core codec config state hook; do source "$1/lib/$m.sh"; done; printf "%s" "$2" | hook_pre_tool_use' _ "$REPO_ROOT" "$input"
}

@test "lazy sourcing: the fast path needs only core, codec, config, state and hook" {
  local repo
  repo=$(blocked_repo "$BATS_TEST_TMPDIR/blocked")
  lazy_run "$(edit_input s1 "$repo" "$repo/a")"
  denied 'conflict with user-service#1'
  lazy_run "$(bash_input s1 "$repo" 'git status')"
  silent
}

@test "lazy sourcing: the fallback and push paths load the check modules on demand" {
  load_lib config gitlab compare intent scan
  publish_intent 102 1 frontend-1 77
  lazy_run "$(edit_input s1 "$FE" "$FE/a.vue")"
  silent
  [ -f "$DECROSSING_HOME/state/s1.hook.json" ]
  rm -f "$DECROSSING_HOME/state/s1.hook.json" "$DECROSSING_HOME/state/s1.hookmem.json"
  lazy_run "$(bash_input s1 "$FE" 'git push')"
  silent
}

@test "MINOR a scope setup error (duplicate service names) is named in the deny reason, in the fallback and in the push check" {
  load_lib config gitlab compare intent scan
  publish_intent 102 1 frontend-1 77
  fl_project 106 other/frontend
  printf 'scope:\n  groups: [sandbox/services]\n  projects: [other/frontend]\n  exclude: []\n' > "$DECROSSING_TEAM_CONFIG"
  hook_run "$(edit_input s1 "$FE" "$FE/a.vue")"
  denied 'decrossing: scope setup error: duplicate service names in the Scope'
  hook_run "$(bash_input s1 "$FE" 'git push')"
  denied 'decrossing: scope setup error: duplicate service names in the Scope'
}

@test "M3-fix2 a push from a repository outside scope.json is silent and runs no check" {
  mkdir -p "$DECROSSING_HOME"
  printf '{"projects":[{"id":1,"name":"x","path":"other/x"}],"sources":[]}\n' > "$DECROSSING_HOME/scope.json"
  stub_hook "$(check_result online true published "$(one_conflict)")" "$(bash_input s1 "$FE" 'git push')"
  silent
  [ ! -f "$BATS_TEST_TMPDIR/check.out.log" ]
}

@test "M3-fix2 a write before the push is named with the write reason, not the push reason" {
  local blocked free
  blocked=$(blocked_repo "$BATS_TEST_TMPDIR/blocked")
  free="$BATS_TEST_TMPDIR/free"
  make_repo "$free" sandbox/services/user-service 2-free
  free=$(cd "$free" && pwd -P)
  hs_repo s1 "$free" 2-free user-service true 2
  hs_feature s1 "$free" user-service#2 published
  stub_hook "$(check_result | jq -c --arg p "$free" '.repos = [{path: $p, service: "user-service", in_scope: true, branch: "2-free", branch_iid: 2}] | .features = []')" "$(bash_input s1 "$free" "sed -i \"\" s/a/b/ $blocked/x && git push")"
  denied 'conflict with user-service#1'
}
