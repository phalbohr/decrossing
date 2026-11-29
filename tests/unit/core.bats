load '../helpers/common'

setup() {
  decrossing_setup
  load_lib
}

@test "dx_home creates the runtime subfolders and prints the path" {
  run dx_home
  [ "$status" -eq 0 ]
  [ "$output" = "$DECROSSING_HOME" ]
  for sub in config sessions run state features events log; do
    [ -d "$DECROSSING_HOME/$sub" ]
  done
}

@test "dx_now prints DECROSSING_NOW when it is set" {
  run dx_now
  [ "$output" = "2026-11-27T10:00:00.000Z" ]
}

@test "dx_now prints the current UTC time in the normalized form when DECROSSING_NOW is unset" {
  unset DECROSSING_NOW
  run dx_now
  [[ $output =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$ ]]
}

@test "dx_time_norm pads the fraction to milliseconds" {
  run dx_time_norm 2026-11-27T10:00:01Z
  [ "$output" = "2026-11-27T10:00:01.000Z" ]
  run dx_time_norm 2026-11-27T10:00:01.5Z
  [ "$output" = "2026-11-27T10:00:01.500Z" ]
  run dx_time_norm 2026-11-27T10:00:01.123456Z
  [ "$output" = "2026-11-27T10:00:01.123Z" ]
}

@test "dx_time_norm rejects a time without Z" {
  run dx_time_norm 2026-11-27T10:00:01
  [ "$status" -eq 2 ]
}

@test "dx_epoch returns integer seconds" {
  run dx_epoch 2026-11-27T10:00:00.000Z
  [ "$status" -eq 0 ]
  [ "$output" = "1795773600" ]
}

@test "dx_epoch rejects an invalid time" {
  run dx_epoch yesterday
  [ "$status" -eq 2 ]
}

@test "dx_age_s is the difference between now and the given time" {
  export DECROSSING_NOW=2026-11-27T10:00:10.000Z
  run dx_age_s 2026-11-27T10:00:00.000Z
  [ "$output" = "10" ]
}

@test "dx_sha256 prints lower-case hex of stdin" {
  run bash -c 'source "$1"; printf abc | dx_sha256' _ "$REPO_ROOT/lib/core.sh"
  [ "$output" = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" ]
}

@test "dx_atomic_write writes stdin to the path and leaves no temporary file" {
  local target="$BATS_TEST_TMPDIR/state.json"
  printf '{"a":1}' | dx_atomic_write "$target"
  [ "$(cat "$target")" = '{"a":1}' ]
  [ -z "$(ls "$BATS_TEST_TMPDIR" | grep tmp || true)" ]
}

@test "dx_timeout returns the output and exit code of a command that ends in time" {
  run dx_timeout 5 printf hello
  [ "$status" -eq 0 ]
  [ "$output" = "hello" ]
}

@test "dx_timeout returns 124 when a command runs past the limit" {
  run dx_timeout 1 sleep 10
  [ "$status" -eq 124 ]
}

@test "dx_timeout limits a shell function, not only an external command" {
  slow() { sleep 10; printf late; }
  run dx_timeout 1 slow
  [ "$status" -eq 124 ]
  [[ $output != *late* ]]
}

@test "dx_timeout returns the exit code of a command that fails in time" {
  run dx_timeout 5 bash -c 'exit 3'
  [ "$status" -eq 3 ]
}

@test "dx_timeout passes stdin to the command" {
  run bash -c 'source "$1"; printf in | dx_timeout 5 cat' _ "$REPO_ROOT/lib/core.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "in" ]
}

@test "dx_timeout kills a command that ignores TERM after the grace period" {
  local start=$SECONDS
  run dx_timeout 1 bash -c 'trap "" TERM; sleep 30'
  [ "$status" -eq 124 ]
  (( SECONDS - start < 5 ))
}

@test "dx_regex_group1 returns group 1 of the first match" {
  run dx_regex_group1 '^(?:[\w-]+/)?(\d+)-' 'feature/12-role-badges'
  [ "$status" -eq 0 ]
  [ "$output" = "12" ]
}

@test "dx_regex_group1 returns 1 without a match" {
  run dx_regex_group1 '^(?:[\w-]+/)?(\d+)-' 'main'
  [ "$status" -eq 1 ]
}

@test "dx_regex_test returns 0 on a match and 1 without a match" {
  run dx_regex_test '^1-' '1-role-badges'
  [ "$status" -eq 0 ]
  run dx_regex_test '^1-' 'role-badges'
  [ "$status" -eq 1 ]
}

@test "dx_pid_alive is true for a running process and false for an exited one" {
  run dx_pid_alive "$$"
  [ "$status" -eq 0 ]
  sleep 0 &
  local done_pid=$!
  wait "$done_pid"
  run dx_pid_alive "$done_pid"
  [ "$status" -eq 1 ]
}

@test "dx_feature_key joins project id and iid" {
  run dx_feature_key '{"project_id":101,"iid":1}'
  [ "$output" = "101-1" ]
}

@test "dx_feature_key rejects a Feature without numeric fields" {
  run dx_feature_key '{"project_id":"101","iid":1}'
  [ "$status" -eq 2 ]
}

@test "dx_ref_split splits a service reference" {
  run dx_ref_split 'user-service#1'
  [ "$output" = '{"service":"user-service","iid":1}' ]
}

@test "dx_ref_split rejects a reference without an issue number" {
  run dx_ref_split 'user-service'
  [ "$status" -eq 2 ]
}

@test "dx_session_id prefers the argument, then DECROSSING_SESSION_ID, then CLAUDE_CODE_SESSION_ID" {
  export DECROSSING_SESSION_ID=env-a CLAUDE_CODE_SESSION_ID=env-b
  run dx_session_id arg
  [ "$output" = "arg" ]
  run dx_session_id ""
  [ "$output" = "env-a" ]
  unset DECROSSING_SESSION_ID
  run dx_session_id
  [ "$output" = "env-b" ]
}

@test "dx_session_id exits 4 when no id is known" {
  unset DECROSSING_SESSION_ID CLAUDE_CODE_SESSION_ID
  run dx_session_id
  [ "$status" -eq 4 ]
}

@test "dx_require_tools passes when the full tool list is present" {
  run dx_require_tools
  [ "$status" -eq 0 ]
}

@test "dx_require_tools names the missing tool and exits 7" {
  run dx_require_tools no-such-tool-decrossing
  [ "$status" -eq 7 ]
  [[ $output == *no-such-tool-decrossing* ]]
}

@test "dx_glab runs DECROSSING_GLAB with the given arguments" {
  local stub="$BATS_TEST_TMPDIR/glab-stub"
  printf '#!/usr/bin/env bash\nprintf "%%s|" "$@"\n' > "$stub"
  chmod +x "$stub"
  DECROSSING_GLAB="$stub" run dx_glab api user
  [ "$output" = "api|user|" ]
}

@test "dx_glab adds --hostname when DECROSSING_GITLAB_HOST is set" {
  local stub="$BATS_TEST_TMPDIR/glab-stub"
  printf '#!/usr/bin/env bash\nprintf "%%s|" "$@"\n' > "$stub"
  chmod +x "$stub"
  DECROSSING_GLAB="$stub" DECROSSING_GITLAB_HOST=gitlab.example.test run dx_glab api user
  [ "$output" = "api|user|--hostname|gitlab.example.test|" ]
}

@test "make_repo creates a repository on the given branch with the origin URL" {
  make_repo "$BATS_TEST_TMPDIR/repo" "sandbox/services/user-service" "1-change-user-roles"
  [ "$(git -C "$BATS_TEST_TMPDIR/repo" branch --show-current)" = "1-change-user-roles" ]
  [ "$(git -C "$BATS_TEST_TMPDIR/repo" remote get-url origin)" = "https://gitlab.example/sandbox/services/user-service.git" ]
}

@test "make_umbrella adds submodules on the given branches" {
  make_umbrella "$BATS_TEST_TMPDIR/umbrella" "user-service:2-user-item-history" "inventory-service:main"
  [ "$(git -C "$BATS_TEST_TMPDIR/umbrella/user-service" branch --show-current)" = "2-user-item-history" ]
  [ -f "$BATS_TEST_TMPDIR/umbrella/.gitmodules" ]
}
