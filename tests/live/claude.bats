load 'helpers'

bats_require_minimum_version 1.5.0

setup_file() {
  live_file_setup
}

setup() {
  live_setup
  command -v claude >/dev/null || skip "claude CLI is not installed"
}

teardown() {
  live_teardown
}

claude_run() {
  local name=$1 prompt=$2
  (
    export DECROSSING_HOME=$BATS_TEST_TMPDIR/home-$name
    cd "${LIVE_CWD[$name]}"
    env -u ANTHROPIC_BASE_URL -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN \
      claude -p "$prompt" --plugin-dir "$REPO_ROOT" --model haiku --output-format stream-json --verbose \
      --allowedTools "Edit" "Bash" --permission-mode acceptEdits < /dev/null
  )
}

@test "real Claude Code: SessionStart starts the watcher, the hook denies an Edit in a blocked repository, the hook allows decrossing status" {
  live_repo A user-service 1-change-user-roles
  live_repo B frontend 1-user-roles-card
  fake_watcher A
  fake_watcher B
  publish A user-service#1 user-service-1 >/dev/null
  publish B frontend#1 frontend-1 >/dev/null
  printf 'a\n' > "${LIVE_CWD[B]}/x.txt"
  run claude_run B "Do two things and report the tool results briefly. 1) Run this exact bash command: $REPO_ROOT/bin/decrossing status 2) Use the Edit tool on x.txt: replace the text a with b."
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep '^{' > "$BATS_TEST_TMPDIR/claude.jsonl"
  jq -c 'select(.type == "system" and .subtype == "hook_response") | {hook: .hook_name, exit: .exit_code}' "$BATS_TEST_TMPDIR/claude.jsonl" > "$BATS_TEST_TMPDIR/hooks.txt" || true
  grep -q SessionStart "$BATS_TEST_TMPDIR/hooks.txt"
  [ "$(cat "${LIVE_CWD[B]}/x.txt")" = a ]
  jq -r 'select(.type == "user") | .message.content[]? | select(.type == "tool_result") | .content | tostring' "$BATS_TEST_TMPDIR/claude.jsonl" > "$BATS_TEST_TMPDIR/results.txt"
  grep -q 'decrossing: conflict with user-service#1' "$BATS_TEST_TMPDIR/results.txt"
}
