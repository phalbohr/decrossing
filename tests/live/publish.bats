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

@test "AT-13 first publish with --issue: note on GitLab, check recorded, no conflict" {
  live_repo A user-service 1-change-user-roles
  fake_watcher A
  run dx A intent publish --issue user-service#1 --file "$REPO_ROOT/tests/fixtures/intents/user-service-1.yaml"
  [ "$status" -eq 0 ]
  [[ $output == *"ref: user-service#1"* ]]
  [[ $output == *"conflicts: none"* ]]
  local pid
  pid=$(pid_of user-service)
  [ "$(glab api "projects/$pid/issues/1/notes" | jq '[.[] | select(.body | startswith("<!-- intent"))] | length')" -eq 1 ]
  [ "$(jq -r '.last_success_check_at != null' "$BATS_TEST_TMPDIR/home-A/features/$pid-1.json")" = true ]
}
