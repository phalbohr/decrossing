load 'helpers'

bats_require_minimum_version 1.5.0

setup_file() {
  live_file_setup
}

setup() {
  live_setup
  live_repo A user-service 1-change-user-roles
  live_repo B frontend 1-user-roles-card
  export LIVE_REQ_LOG=$BATS_TEST_TMPDIR/req.log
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

phase() {
  local label=$1 start end n
  shift
  : > "$LIVE_REQ_LOG"
  start=$EPOCHREALTIME
  "$@"
  end=$EPOCHREALTIME
  n=$(wc -l < "$LIVE_REQ_LOG" | tr -d ' ')
  printf '# phase %s: %s ms, %s glab calls, glab busy %s ms\n' "$label" "$(( (${end/[.,]/} - ${start/[.,]/}) / 1000 ))" "$n" \
    "$(awk '{s += ($2 - $1)} END {printf "%d", s * 1000}' "$LIVE_REQ_LOG")" >&3
  cp "$LIVE_REQ_LOG" "$BATS_TEST_TMPDIR/req-$label.log"
}

@test "perf: first publish, second publish with thread and Notify, check --push" {
  fake_watcher A
  fake_watcher B
  phase publish_first publish A user-service#1 user-service-1
  phase publish_second publish B frontend#1 frontend-1
  phase check_push dx B check --push
  phase check dx B check
  for l in publish_first publish_second check_push; do
    cp "$BATS_TEST_TMPDIR/req-$l.log" "/tmp/perf-req-$l.log"
  done
}

@test "perf: hook Edit latency with two live watchers" {
  start_watcher A
  start_watcher B
  publish A user-service#1 user-service-1 >/dev/null
  publish B frontend#1 frontend-1 >/dev/null
  wait_for B '.features[0].conflicts | length == 1' 120
  sleep 5
  local i start end
  : > "$BATS_TEST_TMPDIR/lat"
  for i in $(seq 1 80); do
    start=$EPOCHREALTIME
    hook_pre B "$(edit_json B "${LIVE_CWD[B]}" "${LIVE_CWD[B]}/src/a.vue")" >/dev/null
    end=$EPOCHREALTIME
    echo $(( (${end/[.,]/} - ${start/[.,]/}) / 1000 )) >> "$BATS_TEST_TMPDIR/lat"
    sleep 0.5
  done
  sort -n "$BATS_TEST_TMPDIR/lat" | awk '{a[NR]=$1} END {printf "# hook edit ms: p50 %d p95 %d max %d\n", a[int(NR/2)+1], a[int(NR*0.95)], a[NR]}' >&3
}

@test "perf: xtrace profile of the second publish" {
  fake_watcher A
  fake_watcher B
  publish A user-service#1 user-service-1 >/dev/null
  (
    export DECROSSING_HOME=$BATS_TEST_TMPDIR/home-B DECROSSING_SESSION_ID=B PS4='+T${EPOCHREALTIME} ${FUNCNAME[0]:-main}: '
    cd "${LIVE_CWD[B]}" && bash -x "$REPO_ROOT/bin/decrossing" intent publish --issue frontend#1 --file "$REPO_ROOT/tests/fixtures/intents/frontend-1.yaml" > /dev/null 2> /tmp/perf-trace.log
  )
}

@test "perf: xtrace profile of the hook Edit" {
  fake_watcher A
  fake_watcher B
  publish A user-service#1 user-service-1 >/dev/null
  publish B frontend#1 frontend-1 >/dev/null
  dx B check >/dev/null
  (
    export DECROSSING_HOME=$BATS_TEST_TMPDIR/home-B DECROSSING_SESSION_ID=B PS4='+T${EPOCHREALTIME} ${FUNCNAME[0]:-main}: '
    edit_json B "${LIVE_CWD[B]}" "${LIVE_CWD[B]}/src/a.vue" | bash -x "$REPO_ROOT/bin/decrossing" hook pre-tool-use > /dev/null 2> /tmp/perf-hook-trace.log
  )
}
