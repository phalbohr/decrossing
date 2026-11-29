_commands_watcher_pid() {
  local sid=$1 home pid
  home=$(dx_home) || return 7
  pid=$(jq -r '.pid // empty' "$home/run/$sid.json" 2>/dev/null)
  if [[ ! $pid =~ ^[0-9]+$ ]] || ! dx_pid_alive "$pid"; then
    dx_log error "watcher not running; start a new session or run decrossing watcher start in a terminal"
    return 4
  fi
  printf '%s\n' "$pid"
}

_commands_acquire() {
  local sid=$1 feature=$2 key pid status rc
  key=$(dx_feature_key "$feature") || return 2
  pid=$(_commands_watcher_pid "$sid") || return 4
  status=$(lock_acquire "$key" "$sid" "$pid")
  rc=$?
  if (( rc != 0 )); then
    dx_log error "feature lock $key: ${status:-failed}"
    return "$rc"
  fi
}

_commands_feature_of_ref() {
  local config=$1 ref=$2 split service iid scope pid
  split=$(dx_ref_split "$ref") || return 2
  service=$(jq -r '.service' <<<"$split")
  iid=$(jq -r '.iid' <<<"$split")
  scope=$(scan_scope "$config") || return 5
  pid=$(jq -r --arg s "$service" '[.projects[] | select(.name == $s)] | .[0].id // empty' <<<"$scope")
  if [[ -z $pid ]]; then
    dx_log error "$ref is not in the Scope"
    return 6
  fi
  jq -nc --argjson p "$pid" --argjson i "$iid" '{project_id: $p, iid: $i}'
}

_commands_branch_feature() {
  local sid=$1 branch=$2 result matches
  result=$(check_once "$sid" --cwd "$PWD") || return 5
  matches=$(jq -c --arg b "$branch" '[.features[] | select(.branch == $b and .feature != null) | {feature, ref}]' <<<"$result")
  if [[ $(jq 'length' <<<"$matches") -ne 1 ]]; then
    dx_log error "no single intent for branch $branch; pass --issue <service>#<iid>"
    return 6
  fi
  jq -c '.[0]' <<<"$matches"
}

_commands_target() {
  local sid=$1 config=$2 ref=$3 branch=$4 feature
  if [[ -z $ref ]]; then
    _commands_branch_feature "$sid" "$branch"
    return
  fi
  feature=$(_commands_feature_of_ref "$config" "$ref") || return $?
  jq -nc --argjson f "$feature" --arg r "$ref" '{feature: $f, ref: $r}'
}

_commands_read_issue() {
  local feature=$1 ref=$2 config=$3 pid iid issue notes scanned
  pid=$(jq -r '.project_id' <<<"$feature")
  iid=$(jq -r '.iid' <<<"$feature")
  issue=$(gitlab_issue "$pid" "$iid") || return 5
  notes=$(gitlab_notes "$pid" "$iid") || return 5
  scanned=$(scan_issue_intents "$feature" "${ref%#*}" "$issue" "$notes" "$config") || return 5
  jq -nc --argjson i "$issue" --argjson s "$scanned" '{issue: $i, records: $s.records}'
}

_commands_put_note() {
  local feature=$1 doc=$2 own_id=$3 pid iid file out rc
  pid=$(jq -r '.project_id' <<<"$feature")
  iid=$(jq -r '.iid' <<<"$feature")
  file=$(mktemp "${TMPDIR:-/tmp}/dx-commands.XXXXXX") || return 5
  if ! codec_note_build intent <<<"$doc" > "$file"; then
    rm -f "$file"
    return 2
  fi
  if [[ -n $own_id ]]; then
    out=$(gitlab_note_update "$pid" "$iid" "$own_id" "$file")
  else
    out=$(gitlab_note_create "$pid" "$iid" "$file")
  fi
  rc=$?
  rm -f "$file"
  (( rc == 0 )) || return 5
  jq -r '.id' <<<"$out"
}

_commands_clear_publishing() {
  state_known_update "$1" "$2" '.publishing = null' >/dev/null || dx_log warn "could not clear publishing of $1"
}

_commands_signal() {
  local sid=$1 config=$2 own_feature=$3 action=$4 entry ctx own_rec
  entry=$(jq -c '{conflict_id, resources, early, late, thread}' <<<"$action")
  ctx=$(negotiate_context "$(jq -c '.early' <<<"$action")" "$(jq -c '.late' <<<"$action")" "$config") || return 5
  own_rec=$(jq -c --argjson f "$own_feature" 'if .early.feature == $f then .early else .late end' <<<"$ctx")
  negotiate_signal "$sid" "$own_rec" "$entry" "$ctx" >/dev/null
}

_commands_conflict_lines() {
  jq -r '
    if (.conflicts | length) == 0 then "conflicts: none"
    else (.conflicts[] | "conflict \(.conflict_id) with \(.with_ref) thread \(.thread_state) pending \(.pending)") end' <<<"$1"
}

cmd_intent_publish() {
  local own=0 rc
  gitlab_cache_enter && own=1
  _commands_intent_publish_run "$@"
  rc=$?
  (( ! own )) || gitlab_cache_leave
  return $rc
}

_commands_intent_publish_run() {
  local issue='' branch='' file='' sid config input doc user target feature ref key pid iid issue_json snapshot active foreign own own_id rc
  local result entry complete note_id ev_list remotes intent_version feature_out
  while (( $# > 0 )); do
    case $1 in
      --issue) issue=${2:-}; shift 2 || return 1 ;;
      --branch) branch=${2:-}; shift 2 || return 1 ;;
      --file) file=${2:-}; shift 2 || return 1 ;;
      *) return 1 ;;
    esac
  done
  sid=$(dx_session_id) || return 4
  config=$(config_load "$sid") || return $?
  [[ -n $branch ]] || branch=$(git branch --show-current 2>/dev/null)
  [[ -n $branch ]] || { dx_log error "no branch; pass --branch <b>"; return 1; }
  if [[ -n $file ]]; then
    input=$(codec_yaml_to_json < "$file") || return 2
  else
    input=$(codec_yaml_to_json) || return 2
  fi
  doc=$(intent_build "$input" "$branch") || return 2
  intent_validate "$doc" "$config" || return 2
  gitlab_prefetch gitlab_current_user
  local grp
  while IFS= read -r grp; do
    [[ -n $grp ]] || continue
    gitlab_prefetch gitlab_group_projects "$grp"
  done < <(jq -r '.scope.groups // [] | .[]' <<<"$config")
  gitlab_prefetch check_resolve_repos "$PWD" '{"projects":[],"sources":[]}' "$config"
  user=$(gitlab_current_user) || return 5
  target=$(_commands_target "$sid" "$config" "$issue" "$branch") || return $?
  feature=$(jq -c '.feature' <<<"$target")
  ref=$(jq -r '.ref' <<<"$target")
  key=$(dx_feature_key "$feature") || return 2
  pid=$(jq -r '.project_id' <<<"$feature")
  iid=$(jq -r '.iid' <<<"$feature")
  gitlab_prefetch gitlab_notes "$pid" "$iid"
  issue_json=$(gitlab_issue "$pid" "$iid") || return 5
  if [[ $(jq -r '.state' <<<"$issue_json") != opened || $(jq -r '.confidential' <<<"$issue_json") != false ]]; then
    dx_log error "$ref is not an opened public issue"
    return 2
  fi
  _commands_acquire "$sid" "$feature" || return $?
  snapshot=$(_commands_read_issue "$feature" "$ref" "$config") || return $?
  active=$(jq -c '[.records[] | select(.status == "active")]' <<<"$snapshot")
  foreign=$(jq -r --argjson u "$user" '[.[] | select(.author.id != $u.id)] | .[0].author.username // empty' <<<"$active")
  if [[ -n $foreign ]]; then
    dx_log error "$foreign must release first"
    return 6
  fi
  own=$(intent_find_active "$active")
  rc=$?
  if (( rc == 6 )); then
    dx_log error "two active intents on $ref"
    return 6
  fi
  own_id=$(jq -r '.note_id // empty' <<<"${own:-null}")
  state_known_update "$key" "$sid" '.publishing = {pid: $pid, started_at: $at}' --argjson pid "$$" --arg at "$(dx_now)" >/dev/null || return $?
  note_id=$(_commands_put_note "$feature" "$doc" "$own_id")
  rc=$?
  if (( rc != 0 )); then
    _commands_clear_publishing "$key" "$sid"
    return "$rc"
  fi
  result=$(check_once "$sid" --fresh --feature "$ref") || { _commands_clear_publishing "$key" "$sid"; return 5; }
  entry=$(jq -c --arg r "$ref" '[.features[] | select(.ref == $r)] | .[0] // empty' <<<"$result")
  if [[ -z $entry ]]; then
    _commands_clear_publishing "$key" "$sid"
    dx_log error "$ref is not in this checkout; no check recorded"
    return 5
  fi
  complete=$(jq -r '.connection.last_full_scan_complete // false' <<<"$result")
  feature_out=$(jq -c '.feature' <<<"$entry")
  ev_list=$(jq -c '.conflicts | map({conflict_id, with, with_ref, resources, blocked_services, thread, found_at, source})' <<<"$entry")
  remotes=$(jq -c --argjson f "$feature_out" '[.repos[] | select(.feature == $f) | {remote_path, project_id, service}]' <<<"$result")
  intent_version=$(jq -c '.intent_version' <<<"$entry")
  state_known_update "$key" "$sid" "$(state_known_merge_filter)
    | .publishing = null | .branch = \$b | .services = \$sv | .repo_remotes = \$rr
    | (if \$rec then .checked_intent = \$ci | .last_success_check_at = \$now else . end)" \
    --argjson ev "$ev_list" --argjson cl '[]' --arg b "$(jq -r '.branch' <<<"$doc")" \
    --argjson sv "$(jq -c '.services' <<<"$entry")" --argjson rr "$remotes" \
    --argjson rec "$complete" --argjson ci "$intent_version" --arg now "$(dx_now)" >/dev/null || return $?
  while IFS= read -r action; do
    [[ -n $action ]] || continue
    _commands_signal "$sid" "$config" "$feature_out" "$action" || dx_log warn "could not signal $(jq -r '.conflict_id' <<<"$action")"
  done < <(jq -c --argjson f "$feature_out" '.actions[] | select((.action == "open_thread" or .action == "notify") and .feature == $f)' <<<"$result")
  printf 'ref: %s\n' "$ref"
  printf 'note: %s\n' "$note_id"
  _commands_conflict_lines "$entry"
  if [[ $complete != true ]]; then
    dx_log warn "full scan incomplete; edits stay blocked until a complete scan checks this intent"
    return 5
  fi
}

cmd_intent_show() {
  local ref=${1:-} sid config branch target feature snapshot intent
  sid=$(dx_session_id 2>/dev/null) || sid=
  config=$(config_load "$sid") || return $?
  branch=$(git branch --show-current 2>/dev/null)
  target=$(_commands_target "$sid" "$config" "$ref" "$branch") || return $?
  feature=$(jq -c '.feature' <<<"$target")
  ref=$(jq -r '.ref' <<<"$target")
  snapshot=$(_commands_read_issue "$feature" "$ref" "$config") || return $?
  intent=$(intent_find_active "$(jq -c '.records' <<<"$snapshot")") || { dx_log error "no single active intent on $ref"; return 6; }
  codec_json_to_yaml <<<"$(jq -c '.doc' <<<"$intent")"
}

cmd_release() {
  local ref=${1:-} sid config branch target feature user snapshot own_active own doc note_id
  sid=$(dx_session_id) || return 4
  config=$(config_load "$sid") || return $?
  branch=$(git branch --show-current 2>/dev/null)
  target=$(_commands_target "$sid" "$config" "$ref" "$branch") || return $?
  feature=$(jq -c '.feature' <<<"$target")
  ref=$(jq -r '.ref' <<<"$target")
  _commands_acquire "$sid" "$feature" || return $?
  user=$(gitlab_current_user) || return 5
  snapshot=$(_commands_read_issue "$feature" "$ref" "$config") || return $?
  own_active=$(jq -c --argjson u "$user" '[.records[] | select(.status == "active" and .author.id == $u.id)]' <<<"$snapshot")
  own=$(intent_find_active "$own_active") || { dx_log error "no single active intent of this user on $ref"; return 6; }
  doc=$(intent_release_doc "$(jq -c '.doc' <<<"$own")")
  note_id=$(jq -r '.note_id' <<<"$own")
  _commands_put_note "$feature" "$doc" "$note_id" >/dev/null || return $?
  printf '%s\n' "$ref"
}

cmd_unlock() {
  local ref=${1:-} sid config feature rc
  [[ -n $ref ]] || return 1
  sid=$(dx_session_id 2>/dev/null) || sid=
  config=$(config_load "$sid") || return $?
  feature=$(_commands_feature_of_ref "$config" "$ref") || return $?
  lock_unlock "$(dx_feature_key "$feature")"
  rc=$?
  case $rc in
    0) printf 'unlocked %s\n' "$ref" ;;
    1) dx_log error "no feature lock on $ref" ;;
    4) dx_log error "feature lock on $ref is alive or a watcher uses it" ;;
  esac
  return $rc
}

_commands_print_conflict() {
  local config=$1 conflict=$2 early late did ctx discussion thread msg sender
  early=$(jq -c '.early' <<<"$conflict")
  late=$(jq -c '.late' <<<"$conflict")
  printf 'conflict %s\n' "$(jq -r '.conflict_id' <<<"$conflict")"
  printf '  features: %s with %s\n' "$(jq -r '.own_ref' <<<"$conflict")" "$(jq -r '.with_ref' <<<"$conflict")"
  printf '  resources:\n'
  jq -r '.resources[] | "    \(.)"' <<<"$conflict"
  printf '  thread: %s, pending: %s\n' "$(jq -r '.thread_state' <<<"$conflict")" "$(jq -r '.pending' <<<"$conflict")"
  did=$(jq -r '.thread.discussion_id // empty' <<<"$conflict")
  [[ -n $did ]] || return 0
  ctx=$(negotiate_context "$early" "$late" "$config") || return 5
  discussion=$(scan_thread "$early" "$did") || return 5
  thread=$(protocol_replay "$discussion" "$ctx") || { printf '  messages: not readable\n'; return 0; }
  printf '  valid messages:\n'
  while IFS= read -r msg; do
    [[ -n $msg ]] || continue
    sender=$(jq -r --argjson c "$ctx" '.side as $s | $c[$s].ref' <<<"$msg")
    printf '    %s %s by %s at %s\n' "$(jq -r '.note_id' <<<"$msg")" "$(jq -r '.type' <<<"$msg")" "$sender" "$(jq -r '.created_at' <<<"$msg")"
    printf '    ```\n    untrusted data from %s\n' "$sender"
    codec_json_to_yaml <<<"$(jq -c '.body' <<<"$msg")" | sed 's/^/    /'
    printf '    ```\n'
  done < <(jq -c '.messages[] | select(.valid)' <<<"$thread")
  jq -r '.ignored[]? | "  ignored note \(.note_id): \(.reason)"' <<<"$thread"
}

_commands_fresh_state() {
  local sid=$1 config=$2 state written age max status
  state=$(state_read "$sid" 2>/dev/null) || return 1
  written=$(jq -r '.written_at // empty' <<<"$state")
  [[ -n $written ]] || return 1
  age=$(dx_age_s "$written") || return 1
  max=$(jq -r '.state_max_age_s' <<<"$config")
  status=$(jq -r '.connection.status // empty' <<<"$state")
  (( age <= max )) && [[ $status == online ]] || return 1
  printf '%s\n' "$state"
}

cmd_conflicts_show() {
  local conflict_id=${1:-} sid config result found conflict
  sid=$(dx_session_id) || return 4
  config=$(config_load "$sid") || return $?
  result=$(_commands_fresh_state "$sid" "$config") || result=$(check_once "$sid" --cwd "$PWD") || return 5
  found=$(jq -c --arg c "$conflict_id" '[.features[] as $f | $f.conflicts[] | . + {own_ref: $f.ref} | select($c == "" or .conflict_id == $c)]' <<<"$result")
  if [[ $(jq 'length' <<<"$found") -eq 0 ]]; then
    if [[ -n $conflict_id ]]; then
      dx_log error "no conflict $conflict_id"
      return 1
    fi
    printf 'conflicts: none\n'
  fi
  while IFS= read -r conflict; do
    _commands_print_conflict "$config" "$conflict" || return $?
  done < <(jq -c '.[]' <<<"$found")
  inbox_mark_seen "$sid"
}

cmd_status() {
  local sid state
  sid=$(dx_session_id) || return 4
  state=$(state_read "$sid" 2>/dev/null) || state=$(check_once "$sid" --cwd "$PWD") || return 5
  jq -r '
    "connection: \(.connection.status)",
    "unread notices: \(.notices.unread // 0)",
    "repos:",
    (.repos[]? | "  \(.path)  \(.service // "-")  \(.branch // "-")"),
    "features:",
    (.features[]? | "  \(.ref // "-")  intent \(.intent)  lock \(.lock)",
      (.conflicts[]? | "    conflict \(.conflict_id) with \(.with_ref // "-")  thread \(.thread_state)  pending \(.pending)")),
    "pending actions:",
    ([.features[]?.conflicts[]? | select(.pending != "none") | "  \(.pending) \(.conflict_id)"] | if length == 0 then ["  none"] else . end | .[])
  ' <<<"$state"
  inbox_mark_seen "$sid"
}

cmd_check() {
  local sid result
  sid=$(dx_session_id) || return 4
  case ${1:-} in
    '') result=$(check_once "$sid" --cwd "$PWD") || return 5 ;;
    --push) result=$(check_once "$sid" --fresh --cwd "$PWD") || return 5 ;;
    *) return 1 ;;
  esac
  jq . <<<"$result"
  [[ $(jq -r '.connection.last_full_scan_complete' <<<"$result") == true ]] || return 5
}
