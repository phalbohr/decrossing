load '../helpers/common'

setup() {
  decrossing_setup
  load_lib config
}

@test "config_get reads a team value from the team file" {
  run config_get scope.groups s1
  [ "$status" -eq 0 ]
  [ "$output" = '["sandbox/services"]' ]
}

@test "config_get reads the default of a key that no file sets" {
  run config_get poll_own_issue_s s1
  [ "$status" -eq 0 ]
  [ "$output" = "10" ]
}

@test "config_get rejects an unknown key" {
  run config_get no_such_key s1
  [ "$status" -eq 1 ]
}

@test "config_set session writes the session file and only that session reads it" {
  run config_set poll_own_issue_s 20 session s1
  [ "$status" -eq 0 ]
  [ -f "$DECROSSING_HOME/sessions/s1.yaml" ]
  run config_get poll_own_issue_s s1
  [ "$output" = "20" ]
  run config_get poll_own_issue_s ""
  [ "$output" = "10" ]
}

@test "session value overrides user value and user value overrides the default" {
  config_set quick_poll_overlap_s 200 user
  run config_get quick_poll_overlap_s s1
  [ "$output" = "200" ]
  config_set quick_poll_overlap_s 300 session s1
  run config_get quick_poll_overlap_s s1
  [ "$output" = "300" ]
  run config_get quick_poll_overlap_s ""
  [ "$output" = "200" ]
}

@test "config_set rejects a team key" {
  run config_set block_mode session session s1
  [ "$status" -eq 2 ]
}

@test "config_set rejects an unknown key" {
  run config_set no_such_key 1 session s1
  [ "$status" -eq 1 ]
}

@test "config_set rejects a value of the wrong type" {
  run config_set poll_own_issue_s 0 session s1
  [ "$status" -eq 2 ]
  run config_set poll_own_issue_s abc session s1
  [ "$status" -eq 2 ]
  run config_set auto_mode yes session s1
  [ "$status" -eq 2 ]
  [ ! -f "$DECROSSING_HOME/sessions/s1.yaml" ]
}

@test "config_set session without a session id returns 4" {
  run config_set poll_own_issue_s 5 session ""
  [ "$status" -eq 4 ]
}

@test "a team key in the user file is ignored with one warning" {
  dx_home >/dev/null
  printf 'block_mode: session\n' > "$DECROSSING_HOME/config.yaml"
  run config_get block_mode s1
  [ "$status" -eq 0 ]
  [[ $output == *"team rule ignored"* ]]
  [ "${lines[-1]}" = '"service"' ]
}

@test "config_load fails on an invalid team value" {
  printf 'poll_own_issue_s: 0\n' > "$DECROSSING_TEAM_CONFIG"
  run config_load s1
  [ "$status" -eq 2 ]
}

@test "config_scope_empty returns 0 for an empty scope and 1 otherwise" {
  run config_scope_empty "$(config_load s1)"
  [ "$status" -eq 1 ]
  export DECROSSING_TEAM_CONFIG="$BATS_TEST_TMPDIR/none.yaml"
  run config_scope_empty "$(config_load s1)"
  [ "$status" -eq 0 ]
}

@test "cmd_config set --user writes the user file and get prints the value" {
  run cmd_config set paused true --user
  [ "$status" -eq 0 ]
  run cmd_config get paused
  [ "$output" = "true" ]
}

@test "cmd_config get prints a team value as JSON" {
  run cmd_config get message_max_bytes
  [ "$status" -eq 0 ]
  [ "$output" = "16384" ]
}
