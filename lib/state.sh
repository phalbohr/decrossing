state_dir() {
  local home
  home=$(dx_home) || return 7
  printf '%s/%s\n' "$home" "$1"
}

state_read() {
  local file
  file="$(state_dir state)/$1.json" || return 7
  [[ -f $file ]] || return 1
  cat "$file"
}

state_write() {
  local file
  file="$(state_dir state)/$1.json" || return 7
  dx_atomic_write "$file"
}

state_known_path() {
  printf '%s/%s.json\n' "$(state_dir features)" "$1"
}

state_known_default() {
  local project=${1%%-*} iid=${1#*-}
  jq -nc --argjson p "$project" --argjson i "$iid" '{
    format: 1, feature: {project_id: $p, iid: $i}, ref: null, checked_intent: null, last_success_check_at: null,
    publishing: null, branch: null, services: [], repo_remotes: [], conflicts: []}'
}

state_known_read() {
  local file
  file=$(state_known_path "$1") || return 7
  if [[ -s $file ]] && jq -e '.' "$file" >/dev/null 2>&1; then
    cat "$file"
  else
    state_known_default "$1"
  fi
}

state_mutex_take() {
  local dir=$1 tries=0 pid mtime
  while (( tries < ${DX_MUTEX_TRIES:-100} )); do
    if mkdir "$dir" 2>/dev/null; then
      printf '%s\n' "$$" > "$dir/pid"
      return 0
    fi
    pid=$(cat "$dir/pid" 2>/dev/null || true)
    mtime=$(stat -f %m "$dir" 2>/dev/null || stat -c %Y "$dir" 2>/dev/null || printf '%s' "$(date +%s)")
    if [[ -n $pid ]] && ! dx_pid_alive "$pid" && (( $(date +%s) - mtime >= ${DX_MUTEX_STALE_S:-10} )); then
      if mv "$dir" "$dir.dead.$$" 2>/dev/null; then
        rm -rf "$dir.dead.$$"
      fi
      continue
    fi
    sleep 0.05
    tries=$((tries + 1))
  done
  return 7
}

state_mutex_drop() {
  rm -rf "$1"
}

state_known_update() {
  local key=$1 sid=$2 filter=$3 file mutex current out rc
  shift 3
  lock_require "$key" "$sid" || return 4
  file=$(state_known_path "$key") || return 7
  mutex="$file.mutex"
  state_mutex_take "$mutex" || return 7
  current=$(state_known_read "$key")
  out=$(jq -c "$@" "$filter" <<<"$current")
  rc=$?
  if (( rc == 0 )); then
    printf '%s\n' "$out" | dx_atomic_write "$file"
    rc=$?
  fi
  state_mutex_drop "$mutex"
  (( rc == 0 )) || return 7
  printf '%s\n' "$out"
}

state_known_merge_filter() {
  cat <<'JQ'
  . as $k
  | ($k.conflicts | map(.conflict_id)) as $have
  | .conflicts = (
      ([.conflicts[] | . as $c | ($ev | map(select(.conflict_id == $c.conflict_id)) | .[0]) as $e
        | select(($cl | index($c.conflict_id)) | not)
        | if $e == null then $c
          else $c + ($e | del(.found_at, .source)) end]
       + [$ev[] | select(.conflict_id as $i | ($have | index($i)) | not)]))
JQ
}

state_known_merge() {
  local known=$1 evaluated=$2 closable=$3
  jq -c --argjson ev "$evaluated" --argjson cl "$closable" "$(state_known_merge_filter)" <<<"$known"
}

state_known_find() {
  local remote=$1 branch=$2 file
  for file in "$(state_dir features)"/*.json; do
    [[ -f $file ]] || continue
    if jq -e --arg r "$remote" --arg b "$branch" '.branch == $b and any(.repo_remotes[]?; .remote_path == $r)' "$file" >/dev/null 2>&1; then
      basename "$file" .json
    fi
  done
}

state_scope_write() {
  local scope file
  scope=$(cat)
  file="$(state_dir .)/scope.json" || return 7
  jq -c --arg t "$(dx_now)" '. + {written_at: $t}' <<<"$scope" | dx_atomic_write "$file"
}

state_scope_read() {
  local file
  file="$(state_dir .)/scope.json" || return 7
  if [[ -s $file ]] && jq -e '.' "$file" >/dev/null 2>&1; then
    cat "$file"
  else
    printf 'null\n'
  fi
}

state_merge_intents() {
  local cache=$1 scan=$2
  jq -nc --argjson cache "$cache" --argjson scan "$scan" '
    def key: "\(.feature.project_id)-\(.feature.iid)";
    def norm: if . == null then "" elif test("\\.[0-9]+Z$") then . else sub("Z$"; ".000Z") end;
    def pick: (map(select(.status == "active")) | sort_by(.note_id) | last) // (sort_by(.note_id) | last);
    ($scan.intents | group_by(key) | map({key: (.[0] | key), value: pick}) | from_entries) as $latest
    | reduce ($latest | to_entries[]) as $e ($cache;
        ($cache[$e.key]) as $old
        | if $old == null or $old.record == null or ($e.value.updated_at | norm) >= ($old.updated_at | norm)
          then .[$e.key] = {record: $e.value, updated_at: $e.value.updated_at, observed_at: $scan.finished_at}
          else . end)
    | if $scan.complete == true then
        reduce (keys[]) as $k (.;
          if ($latest[$k] == null) and (.[$k].record != null) and (($scan.started_at | norm) > (.[$k].observed_at | norm))
          then .[$k] = {record: null, updated_at: .[$k].updated_at, observed_at: $scan.started_at}
          else . end)
      else . end' 2>/dev/null
}

state_merge_quick() {
  local cache=$1 records=$2 observed=$3
  jq -nc --argjson cache "$cache" --argjson recs "$records" --arg at "$observed" '
    def key: "\(.feature.project_id)-\(.feature.iid)";
    def norm: if . == null then "" elif test("\\.[0-9]+Z$") then . else sub("Z$"; ".000Z") end;
    def pick: (map(select(.status == "active")) | sort_by(.note_id) | last) // (sort_by(.note_id) | last);
    reduce ($recs | group_by(key) | map(pick))[] as $r ($cache;
      ($r | key) as $k
      | .[$k] as $old
      | if $old == null or $old.record == null or ($r.updated_at | norm) >= ($old.updated_at | norm)
        then .[$k] = {record: $r, updated_at: $r.updated_at, observed_at: $at}
        else . end)'
}

state_connection_status() {
  local inputs=$1 config=$2
  jq -rn --argjson i "$inputs" --argjson c "$config" --arg now "$(dx_now)" '
    def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
    ($now | epoch) as $n
    | if $i.no_access == true then "no_access"
      elif $i.offline == true then "offline"
      elif (($i.own_polls // {}) | to_entries | any(.value == null or ($n - (.value | epoch)) > ($c.quick_poll_stale_s // 60))) then "stale"
      elif $i.last_full_scan_at == null then "stale"
      elif ($n - ($i.last_full_scan_at | epoch)) > (($c.full_scan_stale_factor // 2) * ($c.full_scan_interval_s // 300)) then "stale"
      else "online" end'
}

state_delete_session() {
  local sid=$1 home
  home=$(dx_home) || return 7
  rm -f "$home/state/$sid.json" "$home/state/$sid.hook.json" "$home/state/$sid.hookmem.json" "$home/sessions/$sid.yaml" \
    "$home/events/$sid.log" "$home/events/$sid.offset" "$home/events/$sid.seen"
}
