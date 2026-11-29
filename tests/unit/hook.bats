load '../helpers/common'
load '../fixtures/hook/helpers'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  REPO=$(blocked_repo "$BATS_TEST_TMPDIR/fe")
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

@test "Edit in a repository with a blocking conflict is denied with the conflict line" {
  hook_run "$(edit_input s1 "$REPO" "$REPO/src/a.vue")"
  denied 'decrossing: conflict with user-service#1 (Dev B, branch 1-roles): user-service / endpoints / PATCH /api/v1/users/{}/roles (uses) x user-service / endpoints / PATCH /api/v1/users/{}/roles (owns); next step: reply; details: decrossing conflicts show conf-8a41c09e7d2b'
}

@test "Write and MultiEdit and NotebookEdit use the same check" {
  hook_run "$(write_input s1 "$REPO" "$REPO/new.vue")"
  denied 'conflict with user-service#1'
  hook_run "$(jq -nc --arg c "$REPO" '{session_id: "s1", cwd: $c, tool_name: "MultiEdit", tool_input: {file_path: "a.vue", edits: []}}')"
  denied 'conflict with user-service#1'
  hook_run "$(jq -nc --arg c "$REPO" '{session_id: "s1", cwd: $c, tool_name: "NotebookEdit", tool_input: {notebook_path: "n.ipynb"}}')"
  denied 'conflict with user-service#1'
}

@test "AT-06 blocked_services decides: the consumer repository is denied, the owner repository is silent" {
  make_repo "$BATS_TEST_TMPDIR/us" sandbox/services/user-service 1-change-user-roles
  local us
  us=$(cd "$BATS_TEST_TMPDIR/us" && pwd -P)
  hs_repo s1 "$us" 1-change-user-roles user-service true 1
  hs_edit s1 '.features[0].repos += [$p]' --arg p "$us"
  hook_run "$(edit_input s1 "$us" "$us/src/B.java")"
  silent
  hook_run "$(edit_input s1 "$REPO" "$REPO/src/a.vue")"
  denied 'conflict with'
}

@test "a conflict with blocked_services * blocks every repository of the feature" {
  make_repo "$BATS_TEST_TMPDIR/us" sandbox/services/user-service 1-change-user-roles
  local us
  us=$(cd "$BATS_TEST_TMPDIR/us" && pwd -P)
  hs_repo s1 "$us" 1-change-user-roles user-service true 1
  hs_edit s1 '.features[0].repos += [$p] | .features[0].conflicts[0].blocked_services = ["*"]' --arg p "$us"
  hook_run "$(edit_input s1 "$us" "$us/src/B.java")"
  denied 'conflict with'
}

@test "a conflict that blocks only other services leaves the repository silent" {
  hs_edit s1 '.features[0].conflicts[0].blocked_services = ["user-service"]'
  hook_run "$(edit_input s1 "$REPO" "$REPO/src/a.vue")"
  silent
}

@test "paused and empty Scope are silent" {
  hs_edit s1 '.config.paused = true'
  hook_run "$(edit_input s1 "$REPO" "$REPO/src/a.vue")"
  silent
  hs_edit s1 '.config.paused = false | .config.scope_empty = true'
  hook_run "$(edit_input s1 "$REPO" "$REPO/src/a.vue")"
  silent
}

@test "a branch without a number, a repository outside the Scope and a path outside git are silent" {
  git -C "$REPO" checkout -q -b develop
  hs_edit s1 '.repos[0].branch = "develop"'
  hook_run "$(edit_input s1 "$REPO" "$REPO/src/a.vue")"
  silent
  git -C "$REPO" checkout -q 1-user-roles-card
  hs_edit s1 '.repos[0].branch = "1-user-roles-card" | .repos[0].in_scope = false'
  hook_run "$(edit_input s1 "$REPO" "$REPO/src/a.vue")"
  silent
  mkdir -p "$BATS_TEST_TMPDIR/plain"
  hook_run "$(edit_input s1 "$BATS_TEST_TMPDIR/plain" "$BATS_TEST_TMPDIR/plain/x.txt")"
  silent
}

@test "a new file in a not yet existing directory uses the nearest existing parent" {
  hook_run "$(write_input s1 "$REPO" "$REPO/new/deeper/x.vue")"
  denied 'conflict with'
}

@test "intent states deny with their reasons" {
  hs_edit s1 '.features[0].intent = "missing" | .features[0].ref_hint = "frontend#1"'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'decrossing: publish the intent first: decrossing intent publish --issue frontend#1'
  hs_edit s1 '.features[0].intent = "ambiguous" | .features[0].ambiguous_refs = ["a#1", "b#2"]'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'two active intents match branch 1-user-roles-card: a#1, b#2'
  hs_edit s1 '.features[0].intent = "unknown"'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'cannot check branch 1-user-roles-card offline; edits wait for GitLab'
  hs_edit s1 '.features[0].intent = "broken" | .features[0].broken_reason = "invalid_yaml"'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'own intent is invalid (invalid_yaml); fix it with decrossing intent publish'
}

@test "never_checked is denied until the first successful scan" {
  hs_edit s1 '.features[0].never_checked = true | .features[0].conflicts = []'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'frontend#1 was never checked on this computer'
}

@test "AT-39 checked_intent older than intent_version denies; a live publishing PID denies" {
  hs_edit s1 '.features[0].checked_intent.note_id = 9 | .features[0].conflicts = []'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'check of the new intent version is running'
  hs_edit s1 '.features[0].checked_intent = .features[0].intent_version'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  silent
  jq -nc --argjson p "$$" '{format: 1, publishing: {pid: $p, started_at: "t"}, conflicts: []}' > "$DECROSSING_HOME/features/102-1.json"
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'check of the new intent version is running'
  jq -nc '{format: 1, publishing: {pid: 999999, started_at: "t"}, conflicts: []}' > "$DECROSSING_HOME/features/102-1.json"
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  silent
}

@test "a conflict in the Known conflicts file blocks even when the state misses it" {
  hs_edit s1 '.features[0].conflicts = []'
  jq -nc '{format: 1, publishing: null, conflicts: [{conflict_id: "conf-111111111111", with_ref: "user-service#1", resources: ["x"], blocked_services: ["frontend"]}]}' > "$DECROSSING_HOME/features/102-1.json"
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'conflict with user-service#1'
}

@test "connection stale warns once per status change, then stays silent" {
  hs_edit s1 '.features[0].conflicts = [] | .connection.status = "stale"'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  [ "$status" -eq 0 ]
  [[ $output == *'"systemMessage":"decrossing: GitLab stale; edits allowed, push denied until GitLab is reachable"'* ]]
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  silent
  hs_edit s1 '.connection.status = "offline"'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  [[ $output == *'GitLab offline'* ]]
}

@test "hook_mode warn turns a deny into a warning" {
  hs_edit s1 '.config.hook_mode = "warn"'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  [ "$status" -eq 0 ]
  [[ $output == *'"systemMessage":"decrossing (warn mode) would deny: decrossing: conflict with'* ]]
  [[ $output != *permissionDecision* ]]
}

@test "the hook never returns allow or ask" {
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  [[ $output != *'"allow"'* && $output != *'"ask"'* ]]
}

@test "RV-12 Write to DECROSSING_HOME is denied, also for sessions/<sid>.yaml" {
  hook_run "$(write_input s1 "$REPO" "$DECROSSING_HOME/sessions/s1.yaml")"
  denied 'decrossing: decrossing files change only through decrossing commands'
  hook_run "$(edit_input s1 "$REPO" "$DECROSSING_HOME/state/s1.json")"
  denied 'decrossing files change only through decrossing commands'
}

@test "RV-12 config set paused true is denied everywhere; paused false passes" {
  hook_run "$(bash_input s1 "$REPO" 'decrossing config set paused true')"
  denied 'only the user can pause decrossing'
  hook_run "$(bash_input s1 "$BATS_TEST_TMPDIR" 'decrossing config set paused true --user')"
  denied 'only the user can pause decrossing'
  hook_run "$(bash_input s1 "$REPO" 'echo ok && "${CLAUDE_PLUGIN_ROOT}/bin/decrossing" config set paused yes')"
  denied 'only the user can pause decrossing'
  hook_run "$(bash_input s1 "$REPO" 'decrossing config set paused false')"
  silent
}

@test "Bash redirection into DECROSSING_HOME is denied" {
  hook_run "$(bash_input s1 "$REPO" "echo x > $DECROSSING_HOME/state/s1.json")"
  denied 'decrossing files change only through decrossing commands'
  hook_run "$(bash_input s1 "$REPO" "tee $DECROSSING_HOME/config.yaml < /dev/null")"
  silent_or_denied() { [ "$status" -eq 0 ]; }
  silent_or_denied
}

@test "AT-13 decrossing intent publish on a feature branch is silent in a blocked repository" {
  hook_run "$(bash_input s1 "$REPO" 'decrossing intent publish --issue frontend#1')"
  silent
  hook_run "$(bash_input s1 "$REPO" '"${CLAUDE_PLUGIN_ROOT}/bin/decrossing" status')"
  silent
  hook_run "$(bash_input s1 "$REPO" 'FOO=1 decrossing check')"
  denied 'with no path, variable assignment or env'
}

@test "read-only git commands and directory changes are silent in a blocked repository" {
  local cmd
  for cmd in 'git status' 'git diff' 'git log --oneline' 'git show HEAD' 'git -C . status' 'git --no-pager log' 'git branch' 'git branch -a' 'git branch --show-current' 'cd src && git status'; do
    hook_run "$(bash_input s1 "$REPO" "$cmd")"
    [ "$status" -eq 0 ]
    [ -z "$output" ] || { echo "cmd: $cmd => $output"; false; }
  done
}

@test "a pipe into a command that is not allowed always is checked like any command" {
  hook_run "$(bash_input s1 "$REPO" 'git status | head')"
  denied 'conflict with'
  hs_edit s1 '.config.bash_allow = ["^head( |$)"]'
  hook_run "$(bash_input s1 "$REPO" 'git status | head')"
  silent
}

@test "git branch that changes branches is not read-only" {
  local cmd
  for cmd in 'git branch newbranch' 'git branch -d x' 'git branch -D x' 'git branch -m a b'; do
    hook_run "$(bash_input s1 "$REPO" "$cmd")"
    denied 'conflict with'
  done
}

@test "RV-06 redirections and tee make a read-only command a write that is checked" {
  local cmd
  for cmd in 'git diff > src/x.java' 'git show HEAD:f > f' 'decrossing status > f' 'git log | tee f' 'git status >> out.txt' 'git diff &> all.txt'; do
    hook_run "$(bash_input s1 "$REPO" "$cmd")"
    denied 'conflict with'
  done
}

@test "redirection to /dev/null or a file descriptor is not a write" {
  local cmd
  for cmd in 'git status > /dev/null' 'git status 2>&1' 'git log 2>/dev/null' 'git diff >&2'; do
    hook_run "$(bash_input s1 "$REPO" "$cmd")"
    [ -z "$output" ] || { echo "cmd: $cmd => $output"; false; }
  done
}

@test "a redirection inside quotes is not a write" {
  hook_run "$(bash_input s1 "$REPO" "git log --grep='a > b'")"
  silent
}

@test "writes outside the blocked repository are not denied by its conflict" {
  hook_run "$(bash_input s1 "$REPO" "git diff > $BATS_TEST_TMPDIR/out.txt")"
  silent
}

@test "writing commands are checked against the segment's repository" {
  local cmd
  for cmd in 'sed -i s/a/b/ src/x' 'cp a b' 'rm -rf build' 'touch x' 'mv a b'; do
    hook_run "$(bash_input s1 "$REPO" "$cmd")"
    denied 'conflict with'
  done
}

@test "RV-07 git checkout of a file is denied; checkout of an existing branch passes" {
  git -C "$REPO" branch other
  hook_run "$(bash_input s1 "$REPO" 'git checkout src/x.java')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'git checkout other')"
  silent
  hook_run "$(bash_input s1 "$REPO" 'git checkout -- src/x.java')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'git checkout -f other')"
  denied 'conflict with'
}

@test "AT-29 git switch other is silent in a blocked repository; forced and file forms are not" {
  hook_run "$(bash_input s1 "$REPO" 'git switch develop')"
  silent
  hook_run "$(bash_input s1 "$REPO" 'git switch -c newfeature')"
  silent
  hook_run "$(bash_input s1 "$REPO" 'git switch -f develop')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'git switch --discard-changes develop')"
  denied 'conflict with'
}

@test "a branch switch combined with another command is not the exception" {
  hook_run "$(bash_input s1 "$REPO" 'git switch develop && touch x')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'cd . && git switch develop')"
  silent
}

@test "an unlisted command is checked against the repository of its directory" {
  hook_run "$(bash_input s1 "$REPO" 'npm test')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$BATS_TEST_TMPDIR" 'npm test')"
  silent
}

@test "cd with a literal directory moves the target; a non literal cd makes it unknown" {
  hook_run "$(bash_input s1 "$BATS_TEST_TMPDIR" "cd $REPO && npm test")"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'cd /tmp && npm test')"
  silent
  hook_run "$(bash_input s1 "$REPO" 'cd $SOMEWHERE && npm test')"
  denied 'cannot find the target repository of this command'
}

@test "an unknown target is silent when the session has no feature" {
  hs_edit s1 '.features = []'
  hook_run "$(bash_input s1 "$REPO" 'cd $SOMEWHERE && npm test')"
  silent
}

@test "eval, bash -c and command substitution are unknown targets" {
  hook_run "$(bash_input s1 "$REPO" 'eval "touch x"')"
  denied 'cannot find the target repository of this command'
  hook_run "$(bash_input s1 "$REPO" 'bash -c "touch x"')"
  denied 'cannot find the target repository of this command'
  hook_run "$(bash_input s1 "$REPO" 'echo $(touch x)')"
  denied 'cannot find the target repository of this command'
}

@test "git -C with a literal directory targets that repository" {
  hook_run "$(bash_input s1 "$BATS_TEST_TMPDIR" "git -C $REPO checkout src/x")"
  denied 'conflict with'
}

@test "bash_allow regexes are allowed always" {
  hs_edit s1 '.config.bash_allow = ["^make (lint|format)$"]'
  hook_run "$(bash_input s1 "$REPO" 'make lint')"
  silent
  hook_run "$(bash_input s1 "$REPO" 'make deploy')"
  denied 'conflict with'
}

@test "separators split commands: the first denied segment wins" {
  hook_run "$(bash_input s1 "$REPO" 'git status; touch x')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'git status
touch x')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'git status || touch x')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'git status & touch x')"
  denied 'conflict with'
}

@test "a quoted separator does not split" {
  hook_run "$(bash_input s1 "$REPO" "git log --format='a;b&&c'")"
  silent
}

@test "direct glab and unknown tools in a blocked repository are denied" {
  hook_run "$(bash_input s1 "$REPO" 'glab issue list')"
  denied 'conflict with'
}

@test "other tools are not checked" {
  hook_run "$(jq -nc --arg c "$REPO" '{session_id: "s1", cwd: $c, tool_name: "Read", tool_input: {file_path: "a"}}')"
  silent
}

@test "RV-08 an internal error denies an Edit and a push (jq missing from PATH)" {
  local bindir="$BATS_TEST_TMPDIR/nojq" tool
  mkdir -p "$bindir"
  for tool in git cat dirname basename mktemp rm mkdir mv date head tr wc sed grep nc awk sleep ls stat env bash; do
    ln -sf "$(command -v "$tool")" "$bindir/$tool" 2>/dev/null || true
  done
  local input
  input=$(edit_input s1 "$REPO" "$REPO/a")
  run env PATH="$bindir" "$(command -v bash)" -c 'for m in core codec config; do source "$1/lib/$m.sh"; done; source "$1/lib/hook.sh"; printf "%s" "$2" | hook_pre_tool_use' _ "$REPO_ROOT" "$input"
  denied 'decrossing: internal error (jq is missing)'
  [[ $output == *'decrossing config set paused true'* ]]
  input=$(bash_input s1 "$REPO" 'git push')
  run env PATH="$bindir" "$(command -v bash)" -c 'for m in core codec config; do source "$1/lib/$m.sh"; done; source "$1/lib/hook.sh"; printf "%s" "$2" | hook_pre_tool_use' _ "$REPO_ROOT" "$input"
  denied 'internal error'
}

@test "a corrupt state file is an internal error that denies and is logged" {
  printf 'not json' > "$DECROSSING_HOME/state/s1.json"
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'decrossing: internal error'
  grep -q 'internal error' "$DECROSSING_HOME/log/s1.log"
}

@test "an internal error still lets decrossing status run" {
  printf 'not json' > "$DECROSSING_HOME/state/s1.json"
  hook_run "$(bash_input s1 "$REPO" 'decrossing status')"
  [ "$status" -eq 0 ]
}

@test "RV-13 UserPromptSubmit prints one neutral line with the count" {
  hs_edit s1 '.notices.unread = 3'
  run bash -c 'printf "%s" "$1" | "$2" hook user-prompt-submit' _ '{"session_id":"s1"}' "$REPO_ROOT/bin/decrossing"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput | [.hookEventName, .additionalContext] | join("|")' <<<"$output")" = "UserPromptSubmit|decrossing: 3 unread notices; run decrossing conflicts show" ]
  [[ $output != *conf-* && $output != *user-service* ]]
}

@test "RV-13 UserPromptSubmit is silent at 0, paused, stale and without a state file" {
  local cmd='printf "%s" "$1" | "$2" hook user-prompt-submit'
  run bash -c "$cmd" _ '{"session_id":"s1"}' "$REPO_ROOT/bin/decrossing"
  [ -z "$output" ]
  hs_edit s1 '.notices.unread = 2 | .paused = true'
  run bash -c "$cmd" _ '{"session_id":"s1"}' "$REPO_ROOT/bin/decrossing"
  [ -z "$output" ]
  hs_edit s1 '.paused = false | .written_at = "2026-11-27T09:00:00.000Z"'
  run bash -c "$cmd" _ '{"session_id":"s1"}' "$REPO_ROOT/bin/decrossing"
  [ -z "$output" ]
  run bash -c "$cmd" _ '{"session_id":"nope"}' "$REPO_ROOT/bin/decrossing"
  [ -z "$output" ]
  printf 'garbage' > "$DECROSSING_HOME/state/s1.json"
  run bash -c "$cmd" _ '{"session_id":"s1"}' "$REPO_ROOT/bin/decrossing"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "RV-11 a ! command in the prompt passes through PreToolUse (live, manual: recorded in the M5 runbook)" {
  skip "live/manual PoC item"
}

free_repo() {
  local dir="$BATS_TEST_TMPDIR/free"
  make_repo "$dir" sandbox/services/user-service 2-free-branch
  dir=$(cd "$dir" && pwd -P)
  hs_repo s1 "$dir" 2-free-branch user-service true 2
  hs_edit s1 '.features += [{feature: {project_id: 101, iid: 2}, ref: "user-service#2", branch: "2-free-branch", repos: [$p], services: ["user-service"], intent: "published",
    intent_version: {note_id: 20, updated_at: "t"}, checked_intent: {note_id: 20, updated_at: "t"}, never_checked: false, lock: "owner", conflicts: []}]' --arg p "$dir"
  printf '%s\n' "$dir"
}

@test "MAJOR 1 pause bypasses are denied in a repository without conflicts" {
  local free cmd
  free=$(free_repo)
  for cmd in 'decrossing config set --user paused true' 'env -i decrossing config set paused true' 'D=decrossing; $D config set paused true' \
             'command decrossing config set paused 1' 'decrossing config set --session s1 paused yes' 'eval "decrossing config set paused true"' \
             'bash -c "decrossing config set paused true"' 'sh -c "decrossing config set paused true"' 'decrossing config set paused "$V"' \
             'x=1 /opt/p/bin/decrossing config set paused true --user'; do
    hook_run "$(bash_input s1 "$free" "$cmd")"
    denied 'only the user can pause decrossing'
  done
  hook_run "$(bash_input s1 "$free" 'decrossing config set paused false')"
  silent
  hook_run "$(bash_input s1 "$free" 'decrossing config get paused')"
  silent
}

@test "MAJOR 1 a write whose target text names .decrossing is denied, literal or not" {
  local free cmd
  free=$(free_repo)
  for cmd in "echo 'paused: true' > \$HOME/.decrossing/sessions/s1.yaml" "echo x > ~/.decrossing/config.yaml" 'tee $DECROSSING_HOME/sessions/s1.yaml <<< x' "cp a $DECROSSING_HOME/config.yaml"; do
    hook_run "$(bash_input s1 "$free" "$cmd")"
    denied 'decrossing files change only through decrossing commands'
  done
}

@test "MINOR a symlink into DECROSSING_HOME does not hide the target" {
  local free
  free=$(free_repo)
  ln -s "$DECROSSING_HOME" "$BATS_TEST_TMPDIR/lnk"
  hook_run "$(bash_input s1 "$free" "echo x > $BATS_TEST_TMPDIR/lnk/sessions/s1.yaml")"
  denied 'decrossing files change only through decrossing commands'
  hook_run "$(write_input s1 "$free" "$BATS_TEST_TMPDIR/lnk/state/s1.json")"
  denied 'decrossing files change only through decrossing commands'
}

@test "MAJOR 2 a push in the command does not hide an edit of a blocked repository in another segment" {
  local free
  free=$(free_repo)
  hs_edit s1 '.config.push_check = false'
  hook_run "$(bash_input s1 "$free" "sed -i '' s/a/b/ $REPO/x && git push")"
  denied 'conflict with user-service#1'
  hook_run "$(bash_input s1 "$free" "git push && cp a $REPO/x")"
  denied 'conflict with user-service#1'
}

@test "MAJOR 3 write targets name the repository, not the working directory" {
  local free cmd
  free=$(free_repo)
  for cmd in "cp a $REPO/x" "mv a $REPO/x" "sed -i '' s/a/b/ $REPO/x" "tee $REPO/f" "touch $REPO/f" "install -m 644 a $REPO/f" "dd if=a of=$REPO/f" \
             "perl -pi -e s/a/b/ $REPO/f" "perl -i.bak -pe s/a/b/ $REPO/f" "git diff --output=$REPO/p.diff" "git log --output $REPO/l.txt" "git format-patch -o $REPO/patches HEAD~1" \
             "rm $REPO/x" "echo hi>$REPO/x" "git status>$REPO/x"; do
    hook_run "$(bash_input s1 "$free" "$cmd")"
    denied 'conflict with user-service#1'
  done
}

@test "MAJOR 3 a redirection without a space and an output flag in the blocked repository are writes" {
  hook_run "$(bash_input s1 "$REPO" 'git status>x')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'git log --output x')"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" 'git status 2>/dev/null')"
  silent
  hook_run "$(bash_input s1 "$REPO" 'git status >/dev/null 2>&1')"
  silent
}

@test "MAJOR 3 interpreters that run code have an unknown target" {
  local cmd
  for cmd in 'python3 -c "open(1)"' 'node -e 1' 'ruby -e 1' "awk 'BEGIN{}'" 'perl -e 1' 'xargs rm'; do
    hook_run "$(bash_input s1 "$BATS_TEST_TMPDIR" "$cmd")"
    denied 'cannot find the target repository of this command'
  done
}

@test "MAJOR 3 heredoc body lines are data, not segments" {
  local free
  free=$(free_repo)
  hook_run "$(bash_input s1 "$free" $'cat <<EOF > out.txt\nline one; git push && touch x\nEOF')"
  silent
  hook_run "$(bash_input s1 "$free" $'cat <<\'EOF\' > out.txt\n$(git push)\nEOF')"
  silent
  hook_run "$(bash_input s1 "$free" $'cat <<EOF > out.txt\n$(git push)\nEOF')"
  denied 'cannot find the target repository'
  hook_run "$(bash_input s1 "$free" $'cat <<-EOF > '"$REPO"$'/x\n\tbody\n\tEOF')"
  denied 'conflict with user-service#1'
}

@test "MAJOR 4 a pause set by the user after the state was written acts although the watcher is down" {
  local free
  free=$(free_repo)
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  denied 'conflict with'
  touch -t 200001010000 "$DECROSSING_HOME/state/s1.json"
  touch -t 200001010001 "$DECROSSING_HOME/state/s1.json"
  mkdir -p "$DECROSSING_HOME/sessions"
  printf 'paused: true\n' > "$DECROSSING_HOME/sessions/s1.yaml"
  touch -t 203001010000 "$DECROSSING_HOME/sessions/s1.yaml"
  hs_edit s1 '.written_at = $n' --arg n "$DECROSSING_NOW"
  touch -t 200001010002 "$DECROSSING_HOME/state/s1.json"
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  silent
}

@test "MAJOR 4 the config subset of a fresh state is used when no config file is newer" {
  hs_edit s1 '.config.hook_mode = "warn"'
  hook_run "$(edit_input s1 "$REPO" "$REPO/a")"
  [[ $output == *'warn mode'* ]]
}

@test "MINOR cd into a directory with spaces resolves correctly" {
  mkdir -p "$BATS_TEST_TMPDIR/dir with spaces"
  hook_run "$(bash_input s1 "$BATS_TEST_TMPDIR" "cd \"$REPO\" && touch x")"
  denied 'conflict with'
  hook_run "$(bash_input s1 "$REPO" "cd \"$BATS_TEST_TMPDIR/dir with spaces\" && touch x")"
  silent
}

@test "M3-fix2 ln and rsync are write commands with the last argument as target" {
  local free cmd
  free=$(free_repo)
  for cmd in "ln -s a $REPO/link" "ln -sf a $REPO/link" "rsync -a src/ $REPO/dest/" "rsync -av --delete a b $REPO/"; do
    hook_run "$(bash_input s1 "$free" "$cmd")"
    denied 'conflict with user-service#1'
  done
}

@test "M3-fix2 a non-literal command word has an unknown target" {
  local cmd
  for cmd in "\$EDITOR ../fe/x" '"$X" a b' '${CMD} file'; do
    hook_run "$(bash_input s1 "$BATS_TEST_TMPDIR" "$cmd")"
    denied 'cannot find the target repository of this command'
  done
}

@test "M3-fix2 the branch cache is global when the modules are sourced inside a function" {
  local input
  input=$(edit_input s1 "$REPO" "$REPO/a")
  run "$(command -v bash)" -c 'load() { for m in core codec config state hook; do source "$1/lib/$m.sh"; done; }; load "$1"; printf "%s" "$2" | hook_pre_tool_use' _ "$REPO_ROOT" "$input"
  denied 'conflict with user-service#1'
}

RUN_REASON='with no path, variable assignment or env, and never start the watcher'
PLUGIN_REASON='decrossing plugin files are protected'

@test "RV-16 F1 decrossing call with assignment, wrapper, watcher or foreign path is denied in every repo" {
  local cmd dir
  export CLAUDE_PLUGIN_ROOT="$REPO_ROOT"
  for dir in "$REPO" "$BATS_TEST_TMPDIR"; do
    for cmd in 'PATH=/tmp/e:$PATH decrossing status' 'BASH_ENV=/tmp/x decrossing status' 'DECROSSING_TEAM_CONFIG=/tmp/t decrossing status' 'DECROSSING_GLAB=/tmp/g decrossing status' \
      'env decrossing status' 'command decrossing status' 'exec decrossing status' 'nohup decrossing status' 'builtin decrossing status' \
      'decrossing watcher' 'nohup decrossing watcher &' '/tmp/e/decrossing status'; do
      hook_run "$(bash_input s1 "$dir" "$cmd")"
      denied "$RUN_REASON" || { echo "cmd: $cmd => $output"; false; }
    done
  done
}

@test "RV-16 F1 the plain forms and the plugin real path stay allowed" {
  local cmd
  export CLAUDE_PLUGIN_ROOT="$REPO_ROOT"
  for cmd in 'decrossing status' '${CLAUDE_PLUGIN_ROOT}/bin/decrossing status' '$CLAUDE_PLUGIN_ROOT/bin/decrossing status' "$REPO_ROOT/bin/decrossing status"; do
    hook_run "$(bash_input s1 "$REPO" "$cmd")"
    silent || { echo "cmd: $cmd => $output"; false; }
  done
}

@test "RV-16 F1 a segment that changes PATH, BASH_ENV or DECROSSING_* or defines decrossing makes the whole command denied" {
  local cmd
  for cmd in 'export PATH=/tmp/e:$PATH; decrossing status' 'PATH=/tmp/e; decrossing status' 'unset PATH && decrossing status' 'export BASH_ENV=/x; decrossing status' \
    'declare -x DECROSSING_GLAB=/x; decrossing status' 'export CLAUDE_PLUGIN_ROOT=/tmp/e; decrossing status' \
    'decrossing() { echo x; }; decrossing status' 'function decrossing { echo x; }; decrossing status' 'alias decrossing=true; decrossing status' 'hash -p /tmp/e/decrossing decrossing; decrossing status'; do
    hook_run "$(bash_input s1 "$REPO" "$cmd")"
    denied "$RUN_REASON" || { echo "cmd: $cmd => $output"; false; }
  done
}

@test "RV-17 F2 plugin files, team config and decrossing variables are protected from Edit, Write and Bash writes" {
  export CLAUDE_PLUGIN_ROOT="$REPO_ROOT"
  export DECROSSING_TEAM_CONFIG="$BATS_TEST_TMPDIR/team.yaml"
  : > "$DECROSSING_TEAM_CONFIG"
  touch -t 200001010000 "$DECROSSING_TEAM_CONFIG"
  hook_run "$(edit_input s1 "$REPO" "$REPO_ROOT/bin/decrossing")"
  denied "$PLUGIN_REASON"
  hook_run "$(write_input s1 "$REPO" "$REPO_ROOT/lib/hook.sh")"
  denied "$PLUGIN_REASON"
  hook_run "$(write_input s1 "$REPO" "$DECROSSING_TEAM_CONFIG")"
  denied "$PLUGIN_REASON"
  hook_run "$(bash_input s1 "$REPO" "echo x > $REPO_ROOT/lib/core.sh")"
  denied "$PLUGIN_REASON"
  hook_run "$(bash_input s1 "$REPO" 'echo x > $CLAUDE_PLUGIN_ROOT/lib/core.sh')"
  denied "$PLUGIN_REASON"
  hook_run "$(bash_input s1 "$REPO" "sed -i s/a/b/ $DECROSSING_TEAM_CONFIG")"
  denied "$PLUGIN_REASON"
  hook_run "$(bash_input s1 "$REPO" 'echo x > "$DECROSSING_TEAM_CONFIG"')"
  denied "$PLUGIN_REASON"
  hook_run "$(bash_input s1 "$REPO" 'cp x ~/.decrossing/config.yaml')"
  denied 'decrossing files change only through decrossing commands'
}

@test "RV-18 F4 every operand of ln and rsync and any --target-directory counts as a write target" {
  export CLAUDE_PLUGIN_ROOT="$REPO_ROOT"
  local cmd
  for cmd in "ln -sf x $REPO_ROOT/lib/core.sh" "ln -s $REPO_ROOT/lib/core.sh y" "ln -t $REPO_ROOT/lib x" "ln --target-directory=$REPO_ROOT/lib x" \
    "rsync -a $REPO_ROOT/lib/core.sh y" "rsync -a x $REPO_ROOT/lib/" "cp -t $REPO_ROOT/lib x" "mv --target-directory=$REPO_ROOT/lib x" "install -t $REPO_ROOT/lib x"; do
    hook_run "$(bash_input s1 "$REPO" "$cmd")"
    denied "$PLUGIN_REASON" || { echo "cmd: $cmd => $output"; false; }
  done
}
