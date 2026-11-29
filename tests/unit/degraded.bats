load '../helpers/common'
load '../fixtures/hook/helpers'
bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  UNUSABLE="$BATS_TEST_TMPDIR/unusable-bash"
  printf '#!/nonexistent/interpreter\n' > "$UNUSABLE"
  chmod +x "$UNUSABLE"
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

feature_repo() {
  local dir=$1 branch=$2
  make_repo "$dir" sandbox/services/frontend "$branch"
  (cd "$dir" && pwd -P)
}

reduced() {
  local payload=$1
  shift
  run env -i PATH=/usr/bin:/bin HOME="$HOME" DECROSSING_HOME="$DECROSSING_HOME" DECROSSING_BASH_CANDIDATES="$UNUSABLE" \
    /bin/bash -c 'printf "%s" "$1" | "$2" "$3" "$4" "$5"' _ "$payload" /bin/bash "$REPO_ROOT/bin/decrossing" "$@"
}

@test "reduced mode denies an edit on a numbered branch when no bash 4.4 is usable" {
  local fe
  fe=$(feature_repo "$BATS_TEST_TMPDIR/fe" 1-user-roles-card)
  reduced "$(edit_input s1 "$fe" "$fe/src/a.vue")" hook pre-tool-use
  [ "$status" -eq 0 ]
  [[ $output == *'"permissionDecision":"deny"'* ]]
  [[ $output == *'reduced mode (bash 4.4 or newer not found)'* ]]
  [[ $output == *'feature branch 1-user-roles-card'* ]]
}

@test "reduced mode is silent on a plain branch" {
  local fe
  fe=$(feature_repo "$BATS_TEST_TMPDIR/plain-branch" main)
  reduced "$(edit_input s1 "$fe" "$fe/src/a.vue")" hook pre-tool-use
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "reduced mode is silent for a path outside any repository" {
  mkdir -p "$BATS_TEST_TMPDIR/outside/src"
  reduced "$(edit_input s1 "$BATS_TEST_TMPDIR/outside" "$BATS_TEST_TMPDIR/outside/src/a.vue")" hook pre-tool-use
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "reduced mode is silent when config.yaml pauses decrossing" {
  local fe
  fe=$(feature_repo "$BATS_TEST_TMPDIR/fe-paused" 1-user-roles-card)
  mkdir -p "$DECROSSING_HOME"
  printf 'paused: true\n' > "$DECROSSING_HOME/config.yaml"
  reduced "$(edit_input s1 "$fe" "$fe/src/a.vue")" hook pre-tool-use
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "reduced mode allows a read-only git command and a branch switch on a feature branch, denies a push" {
  local fe
  fe=$(feature_repo "$BATS_TEST_TMPDIR/fe-bash" 1-user-roles-card)
  reduced "$(bash_input s1 "$fe" "git status")" hook pre-tool-use
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  reduced "$(bash_input s1 "$fe" "git switch main")" hook pre-tool-use
  [ -z "$output" ]
  reduced "$(bash_input s1 "$fe" "git diff > /tmp/x.patch")" hook pre-tool-use
  [[ $output == *'"permissionDecision":"deny"'* ]]
  reduced "$(bash_input s1 "$fe" "git push origin 1-user-roles-card")" hook pre-tool-use
  [[ $output == *'"permissionDecision":"deny"'* ]]
}

@test "reduced mode session start prints one systemMessage with the cause and the fix" {
  reduced '{}' hook session-start
  [ "$status" -eq 0 ]
  [ "$output" = '{"systemMessage":"decrossing: reduced mode (bash 4.4 or newer not found; install it with brew install bash). Edits on feature branches are blocked until decrossing runs fully."}' ]
}

@test "missing jq under bash 4.4 or newer uses reduced mode, read with sed, and denies a numbered branch" {
  local fe tools payload
  fe=$(feature_repo "$BATS_TEST_TMPDIR/fe-nojq" 1-user-roles-card)
  payload=$(edit_input s1 "$fe" "$fe/src/a.vue")
  tools=$(path_without jq)
  run env -i PATH="$tools" DECROSSING_HOME="$DECROSSING_HOME" "$BASH" -c 'printf "%s" "$1" | "$2" "$3" "$4" "$5"' _ "$payload" "$BASH" "$REPO_ROOT/bin/decrossing" hook pre-tool-use
  [ "$status" -eq 0 ]
  [[ $output == *'"permissionDecision":"deny"'* ]]
  [[ $output == *'reduced mode (jq not found)'* ]]
}

reduced_mode() {
  local mode=$1 payload=$2 path
  if [[ $mode == jq ]]; then
    path="$(dirname "$(command -v jq)"):/usr/bin:/bin"
  else
    path=$(path_without jq)
  fi
  run env -i PATH="$path" HOME="$HOME" DECROSSING_HOME="$DECROSSING_HOME" CLAUDE_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-}" \
    DECROSSING_TEAM_CONFIG="${DECROSSING_TEAM_CONFIG:-}" DECROSSING_BASH_CANDIDATES="$UNUSABLE" \
    /bin/bash -c 'printf "%s" "$1" | "$2" "$3" "$4" "$5"' _ "$payload" /bin/bash "$REPO_ROOT/bin/decrossing" hook pre-tool-use
}

@test "reduced mode denies a write of paused to a session file even on a plain branch, both read paths" {
  local plain mode
  plain=$(feature_repo "$BATS_TEST_TMPDIR/plain-write" main)
  for mode in jq sed; do
    reduced_mode "$mode" "$(write_input s1 "$plain" "$DECROSSING_HOME/sessions/s1.yaml")"
    [ "$status" -eq 0 ]
    [[ $output == *'"permissionDecision":"deny"'* ]]
    [[ $output == *'decrossing files change only through decrossing commands'* ]]
  done
}

@test "reduced mode denies an edit under CLAUDE_PLUGIN_ROOT and under the team config, both read paths" {
  local plain mode
  plain=$(feature_repo "$BATS_TEST_TMPDIR/plain-root" main)
  export CLAUDE_PLUGIN_ROOT="$BATS_TEST_TMPDIR/plugin"
  export DECROSSING_TEAM_CONFIG="$BATS_TEST_TMPDIR/team.yaml"
  for mode in jq sed; do
    reduced_mode "$mode" "$(edit_input s1 "$plain" "$CLAUDE_PLUGIN_ROOT/lib/hook.sh")"
    [[ $output == *'decrossing files change only through decrossing commands'* ]]
    reduced_mode "$mode" "$(edit_input s1 "$plain" "$DECROSSING_TEAM_CONFIG")"
    [[ $output == *'decrossing files change only through decrossing commands'* ]]
  done
  unset CLAUDE_PLUGIN_ROOT DECROSSING_TEAM_CONFIG
}

@test "reduced mode denies a Bash write of paused to a session file, both read paths" {
  local plain mode
  plain=$(feature_repo "$BATS_TEST_TMPDIR/plain-bash" main)
  mkdir -p "$DECROSSING_HOME/sessions"
  for mode in jq sed; do
    reduced_mode "$mode" "$(bash_input s1 "$DECROSSING_HOME/sessions" "echo paused: true >> s1.yaml")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$plain" "echo paused: true >> .decrossing/sessions/s1.yaml")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
  done
}

@test "reduced mode denies a multi-line or backslash Bash command on a feature branch, both read paths" {
  local fe mode cmd
  fe=$(feature_repo "$BATS_TEST_TMPDIR/fe-newline" 1-user-roles-card)
  cmd=$(printf 'git status\nrm -rf src')
  for mode in jq sed; do
    reduced_mode "$mode" "$(bash_input s1 "$fe" "$cmd")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$fe" 'git status \')"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$fe" 'git status')"
    [ -z "$output" ]
    reduced_mode "$mode" "$(bash_input s1 "$fe" 'git log -p')"
    [ -z "$output" ]
  done
}

@test "reduced mode allows only git switch as a branch switch on a feature branch, both read paths" {
  local fe mode
  fe=$(feature_repo "$BATS_TEST_TMPDIR/fe-switch" 1-user-roles-card)
  for mode in jq sed; do
    reduced_mode "$mode" "$(bash_input s1 "$fe" 'git checkout x.txt')"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$fe" 'git checkout main')"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$fe" 'git switch main')"
    [ -z "$output" ]
  done
}

@test "reduced mode denies quote-split pause and home forms in a Bash command, both read paths" {
  local plain mode h
  plain=$(feature_repo "$BATS_TEST_TMPDIR/plain-quote" main)
  mkdir -p "$DECROSSING_HOME/sessions"
  h=$DECROSSING_HOME
  for mode in jq sed; do
    reduced_mode "$mode" "$(bash_input s1 "$plain" "echo pau''sed: true > ~/.dec''rossing/sessions/s1.yaml")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$plain" "echo ok > ${h:0:1}''${h:1}/sessions/s1.yaml")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$plain" "echo ok > \"${h:0:1}\"\"${h:1}/sessions/s1.yaml\"")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
  done
}

@test "reduced mode denies a glob Bash command that names a decrossing or pause fragment, both read paths" {
  local plain mode
  plain=$(feature_repo "$BATS_TEST_TMPDIR/plain-glob" main)
  for mode in jq sed; do
    reduced_mode "$mode" "$(bash_input s1 "$plain" "printf 'pa%sed: true' us > ~/.decrossin?/sessions/s1.yaml")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$plain" "ls ~/.dec*")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(bash_input s1 "$plain" "ls src/*.vue")"
    [ -z "$output" ]
  done
}

@test "reduced mode denies an Edit or Write path with dot segments, both read paths" {
  local plain mode
  plain=$(feature_repo "$BATS_TEST_TMPDIR/plain-dots" main)
  for mode in jq sed; do
    reduced_mode "$mode" "$(write_input s1 "$plain" "$plain/../home/sessions/s1.yaml")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(edit_input s1 "$plain" "$plain/./src/a.vue")"
    [[ $output == *'"permissionDecision":"deny"'* ]]
    reduced_mode "$mode" "$(edit_input s1 "$plain" "$plain/src/a.vue")"
    [ -z "$output" ]
  done
}
