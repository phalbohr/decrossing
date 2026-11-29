REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

if [[ -z ${DECROSSING_SANDBOX_GROUP:-} && -f $REPO_ROOT/tests/live/.env ]]; then
  set -a
  source "$REPO_ROOT/tests/live/.env"
  set +a
fi

live_require() {
  [[ -n ${DECROSSING_SANDBOX_GROUP:-} ]] || skip "DECROSSING_SANDBOX_GROUP is not set"
}

live_enc() {
  jq -rn --arg v "$1" '$v | @uri'
}

live_file_setup() {
  live_require
  export DECROSSING_SANDBOX_GROUP
  LIVE_DIR=$BATS_FILE_TMPDIR
  export LIVE_IDS_FILE=$LIVE_DIR/ids
  glab api "groups/$(live_enc "$DECROSSING_SANDBOX_GROUP")/projects?include_subgroups=true&per_page=100" > "$LIVE_DIR/projects.json"
  jq -r '.[].id' "$LIVE_DIR/projects.json" > "$LIVE_IDS_FILE"
}

pid_of() {
  jq -r --arg n "$1" '[.[] | select(.name == $n)][0].id' "$BATS_FILE_TMPDIR/projects.json"
}

live_reset() {
  local pid iid id
  while IFS=$'\t' read -r pid iid; do
    for id in $("$REPO_ROOT/tests/live/glab-guard" api "projects/$pid/issues/$iid/notes?per_page=100" | jq -r '.[] | select(.system == false) | .id'); do
      "$REPO_ROOT/tests/live/glab-guard" api -X DELETE "projects/$pid/issues/$iid/notes/$id" >/dev/null
    done
  done < <("$REPO_ROOT/tests/live/glab-guard" api "groups/$(live_enc "$DECROSSING_SANDBOX_GROUP")/issues?state=opened&per_page=100" | jq -r '.[] | select(.user_notes_count > 0) | [.project_id, .iid] | @tsv')
}

live_setup() {
  live_require
  export DECROSSING_SANDBOX_GROUP
  export LIVE_IDS_FILE=$BATS_FILE_TMPDIR/ids
  export DECROSSING_GLAB=$REPO_ROOT/tests/live/glab-guard
  export CLAUDE_PLUGIN_ROOT=$REPO_ROOT
  export DECROSSING_INBOX=file
  export DECROSSING_TEAM_CONFIG=$BATS_TEST_TMPDIR/decrossing.yaml
  printf 'scope:\n  groups:\n    - %s\n  projects: []\n  exclude: []\npush_check: true\n' "$DECROSSING_SANDBOX_GROUP" > "$DECROSSING_TEAM_CONFIG"
  FAKES=()
  WATCHERS=()
  live_reset
}

live_teardown() {
  local p
  for p in "${WATCHERS[@]:-}" "${FAKES[@]:-}"; do
    [[ -n $p ]] && kill "$p" 2>/dev/null || true
  done
  [[ -n ${DECROSSING_SANDBOX_GROUP:-} ]] && live_reset || true
}

as() {
  local name=$1
  shift
  (
    export DECROSSING_HOME=$BATS_TEST_TMPDIR/home-$name DECROSSING_SESSION_ID=$name
    cd "${LIVE_CWD[$name]:-$BATS_TEST_TMPDIR}" && "$@"
  )
}

declare -gA LIVE_CWD=()

dx() {
  local name=$1
  shift
  as "$name" "$REPO_ROOT/bin/decrossing" "$@"
}

live_repo() {
  local name=$1 service=$2 branch=$3 dir=$BATS_TEST_TMPDIR/repo-$1
  git init -q "$dir"
  git -C "$dir" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
  git -C "$dir" checkout -q -B "$branch"
  git -C "$dir" remote add origin "https://gitlab.com/$DECROSSING_SANDBOX_GROUP/$service.git"
  LIVE_CWD[$name]=$dir
}

fake_watcher() {
  local name=$1 home=$BATS_TEST_TMPDIR/home-$1
  mkdir -p "$home/run"
  sleep 3000 &
  FAKES+=($!)
  jq -nc --arg s "$name" --argjson p $! '{session_id: $s, pid: $p, cwd: "/", started_at: "2026-01-01T00:00:00.000Z"}' > "$home/run/$name.json"
}

publish() {
  local name=$1 ref=$2 fixture=$3
  dx "$name" intent publish --issue "$ref" --file "$REPO_ROOT/tests/fixtures/intents/$fixture.yaml"
}

start_watcher() {
  local name=$1 home=$BATS_TEST_TMPDIR/home-$1 pid
  mkdir -p "$home/sessions"
  printf 'poll_own_issue_s: 1\npoll_thread_s: 1\nfull_scan_interval_s: 20\n' > "$home/sessions/$name.yaml"
  (
    export DECROSSING_HOME=$home DECROSSING_SESSION_ID=$name DECROSSING_TICK=1
    cd "${LIVE_CWD[$name]}" && exec "$REPO_ROOT/bin/decrossing" watcher run --session "$name" --cwd "${LIVE_CWD[$name]}" > "$home/watcher.out" 2>&1
  ) &
  WATCHERS+=($!)
  local i
  for (( i = 0; i < 30; i++ )); do
    [[ -f $home/run/$name.json ]] && return 0
    sleep 0.5
  done
  return 1
}

wait_for() {
  local name=$1 filter=$2 timeout=${3:-90} file i
  file=$BATS_TEST_TMPDIR/home-$name/state/$name.json
  for (( i = 0; i < timeout; i++ )); do
    if [[ -f $file ]] && jq -e "$filter" "$file" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

state_of() {
  jq -c "$2" "$BATS_TEST_TMPDIR/home-$1/state/$1.json"
}

live_time() {
  local label=$1 start end
  shift
  start=$EPOCHREALTIME
  "$@"
  local rc=$?
  end=$EPOCHREALTIME
  printf '# timing %s: %s ms\n' "$label" "$(( (${end/[.,]/} - ${start/[.,]/}) / 1000 ))" >&3
  return $rc
}

conflict_key_of() {
  jq -r '.features[0].conflicts[0].conflict_id' "$BATS_TEST_TMPDIR/home-$1/state/$1.json"
}
