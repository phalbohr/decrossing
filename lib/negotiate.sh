negotiate_feature_ref() {
  local project service
  project=$(gitlab_project "$(jq -r '.project_id' <<<"$1")") || return 5
  service=$(jq -r '.name' <<<"$project")
  printf '%s#%s\n' "$service" "$(jq -r '.iid' <<<"$1")"
}

negotiate_side_of() {
  local entry=$1 sid=$2 early late
  early=$(jq -c '.early' <<<"$entry")
  late=$(jq -c '.late' <<<"$entry")
  if lock_require "$(dx_feature_key "$early")" "$sid"; then
    printf 'early\n'
  elif lock_require "$(dx_feature_key "$late")" "$sid"; then
    printf 'late\n'
  else
    return 4
  fi
}

negotiate_latest_record() {
  local feature=$1 ref=$2 config=$3 pid iid issue notes result
  pid=$(jq -r '.project_id' <<<"$feature")
  iid=$(jq -r '.iid' <<<"$feature")
  issue=$(gitlab_issue "$pid" "$iid") || return 5
  notes=$(gitlab_notes "$pid" "$iid") || return 5
  result=$(scan_issue_intents "$feature" "${ref%#*}" "$issue" "$notes" "$config") || return 5
  if [[ $(jq '.errors | length' <<<"$result") -gt 0 ]]; then
    dx_log error "intent of $ref is not readable: $(jq -c '.errors' <<<"$result")"
    return 5
  fi
  jq -c '(.records | map(select(.status == "active")) | sort_by(.note_id) | last) // (.records | sort_by(.note_id) | last)' <<<"$result"
}

negotiate_context() {
  local early=$1 late=$2 config=$3 early_ref=${4:-} late_ref=${5:-} early_record late_record side
  for side in "$early" "$late"; do
    gitlab_prefetch gitlab_project "$(jq -r '.project_id' <<<"$side")"
    gitlab_prefetch gitlab_issue "$(jq -r '.project_id' <<<"$side")" "$(jq -r '.iid' <<<"$side")"
    gitlab_prefetch gitlab_notes "$(jq -r '.project_id' <<<"$side")" "$(jq -r '.iid' <<<"$side")"
  done
  [[ -n $early_ref ]] || early_ref=$(negotiate_feature_ref "$early") || return 5
  [[ -n $late_ref ]] || late_ref=$(negotiate_feature_ref "$late") || return 5
  early_record=$(negotiate_latest_record "$early" "$early_ref" "$config") || return 5
  late_record=$(negotiate_latest_record "$late" "$late_ref" "$config") || return 5
  jq -nc --argjson e "$early_record" --argjson l "$late_record" --argjson c "$config" '{early: $e, late: $l, config: $c}'
}

negotiate_fresh_threads() {
  local early=$1 conflict_id=$2 late=$3 context=$4 discussions rc
  discussions=$(DX_NO_CACHE=1 scan_threads "$early")
  rc=$?
  (( rc == 0 )) || return 5
  protocol_find_thread "$discussions" "$conflict_id" "$early" "$late" "$context"
  rc=$?
  (( rc == 0 )) || return 5
}

negotiate_require_author() {
  local record=$1 user
  user=$(gitlab_current_user) || return 5
  if [[ $(jq -r --argjson u "$user" '.author.id == $u.id' <<<"$record") != true ]]; then
    dx_log error "the GitLab user is not the author of the intent of $(jq -r '.ref' <<<"$record")"
    return 4
  fi
}

negotiate_body_file() {
  local marker=$1 doc=$2 file
  file=$(mktemp "${TMPDIR:-/tmp}/dx-neg.XXXXXX") || return 5
  if ! codec_note_build "$marker" <<<"$doc" > "$file"; then
    rm -f "$file"
    return 2
  fi
  printf '%s\n' "$file"
}

negotiate_open_thread() {
  local sid=$1 entry=$2 early_record=$3 late_record=$4 config context early late side sender found did doc file rc
  early=$(jq -c '.feature' <<<"$early_record")
  late=$(jq -c '.feature' <<<"$late_record")
  entry=$(jq -c --argjson e "$early" --argjson l "$late" '.early = $e | .late = $l' <<<"$entry")
  side=$(negotiate_side_of "$entry" "$sid") || return 4
  config=$(config_load "$sid") || return 5
  context=$(jq -nc --argjson e "$early_record" --argjson l "$late_record" --argjson c "$config" '{early: $e, late: $l, config: $c}')
  negotiate_require_author "$(jq -c --arg s "$side" '.[$s]' <<<"$context")" || return $?
  found=$(negotiate_fresh_threads "$early" "$(jq -r '.conflict_id' <<<"$entry")" "$late" "$context") || return 5
  did=$(jq -r '.thread.discussion_id // empty' <<<"$found")
  if [[ -n $did ]]; then
    printf '%s\n' "$did"
    return 0
  fi
  sender=$(jq -c --arg s "$side" '.[$s]' <<<"$entry")
  doc=$(jq -nc --arg k "$(jq -r '.conflict_id' <<<"$entry")" --argjson s "$sender" --argjson e "$early" --argjson l "$late" --argjson r "$(jq -c '.resources | sort' <<<"$entry")" \
    '{protocol_version: 1, conflict_id: $k, sender: $s, early: $e, late: $l, conflict: $r}')
  file=$(negotiate_body_file decross:conflict "$doc") || return 5
  gitlab_discussion_create "$(jq -r '.project_id' <<<"$early")" "$(jq -r '.iid' <<<"$early")" "$file" >/dev/null
  rc=$?
  rm -f "$file"
  (( rc == 0 )) || return 5
  found=$(negotiate_fresh_threads "$early" "$(jq -r '.conflict_id' <<<"$entry")" "$late" "$context") || return 5
  did=$(jq -r '.thread.discussion_id // empty' <<<"$found")
  if [[ -z $did ]]; then
    dx_log error "no valid thread after creating one"
    return 5
  fi
  printf '%s\n' "$did"
}

negotiate_notify() {
  local sid=$1 entry=$2 thread=$3 side sender doc file rc created
  side=$(negotiate_side_of "$entry" "$sid") || return 4
  sender=$(jq -c --arg s "$side" '.[$s]' <<<"$entry")
  doc=$(jq -nc --arg k "$(jq -r '.conflict_id' <<<"$entry")" --argjson s "$sender" --argjson t "$thread" \
    '{protocol_version: 1, conflict_id: $k, sender: $s, thread: {project_id: $t.project_id, iid: $t.iid, discussion_id: $t.discussion_id}}')
  file=$(negotiate_body_file decross:notify "$doc") || return 5
  created=$(gitlab_note_create "$(jq -r '.late.project_id' <<<"$entry")" "$(jq -r '.late.iid' <<<"$entry")" "$file")
  rc=$?
  rm -f "$file"
  (( rc == 0 )) || return 5
  jq -r '.id' <<<"$created"
}

negotiate_signal() {
  local sid=$1 own_record=$2 entry=$3 context=$4 early late own side did thread notes
  early=$(jq -c '.early.feature' <<<"$context")
  late=$(jq -c '.late.feature' <<<"$context")
  own=$(jq -c '.feature' <<<"$own_record")
  lock_require "$(dx_feature_key "$own")" "$sid" || return 4
  entry=$(jq -c --argjson e "$early" --argjson l "$late" '.early = $e | .late = $l' <<<"$entry")
  side=early
  [[ $(jq -r --argjson o "$own" '.project_id == $o.project_id and .iid == $o.iid' <<<"$early") == true ]] || side=late
  if [[ $(jq -r '.thread // null | . != null' <<<"$entry") == true ]]; then
    thread=$(jq -c '.thread' <<<"$entry")
  else
    did=$(negotiate_open_thread "$sid" "$entry" "$(jq -c '.early' <<<"$context")" "$(jq -c '.late' <<<"$context")") || return $?
    thread=$(jq -nc --argjson e "$early" --arg d "$did" '{project_id: $e.project_id, iid: $e.iid, discussion_id: $d}')
  fi
  notes=$(gitlab_notes "$(jq -r '.project_id' <<<"$late")" "$(jq -r '.iid' <<<"$late")") || return 5
  if ! protocol_notify_ok "$notes" "$(jq -r '.conflict_id' <<<"$entry")" "$thread" "$context"; then
    negotiate_notify "$sid" "$entry" "$thread" >/dev/null || return $?
  fi
  jq -c --argjson t "$thread" '.thread = $t' <<<"$entry"
}

negotiate_write() {
  local sid=$1 early=$2 late=$3 did=$4 type=$5 content=$6 early_ref=${7:-} late_ref=${8:-} side=${9:-} entry sender config context discussion thread doc marker round file created rc
  entry=$(jq -nc --argjson e "$early" --argjson l "$late" '{early: $e, late: $l}')
  if [[ -n $side ]]; then
    sender=$(jq -c --arg s "$side" '.[$s]' <<<"$entry")
    lock_require "$(dx_feature_key "$sender")" "$sid" || return 4
  else
    side=$(negotiate_side_of "$entry" "$sid") || return 4
    sender=$(jq -c --arg s "$side" '.[$s]' <<<"$entry")
  fi
  config=$(config_load "$sid") || return 5
  context=$(negotiate_context "$early" "$late" "$config" "$early_ref" "$late_ref") || return 5
  negotiate_require_author "$(jq -c --arg s "$side" '.[$s]' <<<"$context")" || return $?
  discussion=$(scan_thread "$early" "$did") || return 5
  thread=$(protocol_replay "$discussion" "$context") || return 5
  doc=$(protocol_build "$type" "$content" "$thread" "$sender" "$context")
  rc=$?
  (( rc == 0 )) || return "$rc"
  marker="decross:$type"
  round=$(jq -r '.round // empty' <<<"$doc")
  if [[ $type == proposal || $type == counter ]]; then
    marker="$marker round=$round"
  fi
  file=$(negotiate_body_file "$marker" "$doc") || return 5
  created=$(gitlab_discussion_note_create "$(jq -r '.project_id' <<<"$early")" "$(jq -r '.iid' <<<"$early")" "$did" "$file")
  rc=$?
  rm -f "$file"
  (( rc == 0 )) || return 5
  jq -r '.id' <<<"$created"
}

negotiate_conflict_candidates() {
  local sid=$1 conflict_id=$2 state home file key out='[]'
  if state=$(state_read "$sid" 2>/dev/null); then
    out=$(jq -c --arg k "$conflict_id" '
      [.features[] | . as $f | .conflicts[]? | select(.conflict_id == $k)
        | {own: $f.feature, own_ref: $f.ref, with: .with, with_ref: .with_ref, thread: .thread, resources: .resources}]' <<<"$state")
    if [[ $(jq 'length' <<<"$out") -gt 0 ]]; then
      printf '%s\n' "$out"
      return 0
    fi
  fi
  home=$(dx_home) || return 5
  for file in "$home"/features/*.json; do
    [[ -f $file ]] || continue
    key=$(basename "$file" .json)
    [[ $(lock_status "$key" "$sid") == owner ]] || continue
    out=$(jq -c --arg k "$conflict_id" --argjson out "$out" '
      . as $f | $out + [.conflicts[]? | select(.conflict_id == $k)
        | {own: $f.feature, own_ref: $f.ref, with: .with, with_ref: .with_ref, thread: .thread, resources: .resources}]' "$file")
  done
  printf '%s\n' "$out"
}

negotiate_conflict_of() {
  local sid=$1 conflict_id=$2 as_ref=${3:-} cands count
  cands=$(negotiate_conflict_candidates "$sid" "$conflict_id") || return 5
  if [[ -n $as_ref ]]; then
    cands=$(jq -c --arg r "$as_ref" 'map(select(.own_ref == $r))' <<<"$cands")
  fi
  count=$(jq 'length' <<<"$cands")
  if (( count > 1 )); then
    dx_log error "this session leads several features of conflict $conflict_id; use --as <ref>"
    return 6
  fi
  jq -c '.[0] // empty' <<<"$cands"
}

negotiate_pair_of() {
  local info=$1
  jq -c '
    if .thread == null then empty
    elif (.thread.project_id == .own.project_id and .thread.iid == .own.iid) then {early: .own, late: .with, early_ref: .own_ref, late_ref: .with_ref, did: .thread.discussion_id, own_side: "early"}
    else {early: .with, late: .own, early_ref: .with_ref, late_ref: .own_ref, did: .thread.discussion_id, own_side: "late"} end' <<<"$info"
}

negotiate_post() {
  local sid=$1 type=$2 conflict_id=$3 file=${4:-} as_ref=${5:-} info pair content rc
  case $type in
    ready|proposal|counter|accept|decision|escalate) ;;
    *) return 2 ;;
  esac
  info=$(negotiate_conflict_of "$sid" "$conflict_id" "$as_ref")
  rc=$?
  (( rc == 0 )) || return "$rc"
  [[ -n $info ]] || return 2
  pair=$(negotiate_pair_of "$info")
  [[ -n $pair ]] || return 3
  lock_require "$(dx_feature_key "$(jq -c '.own' <<<"$info")")" "$sid" || return 4
  if [[ -n $file && -s $file ]]; then
    content=$(codec_yaml_to_json < "$file") || return 2
  else
    content='{}'
  fi
  if [[ $type == escalate && $(jq -r '.reason // ""' <<<"$content") == apply_conflict ]]; then
    dx_log error "apply_conflict is reserved for the script"
    return 2
  fi
  negotiate_write "$sid" "$(jq -c '.early' <<<"$pair")" "$(jq -c '.late' <<<"$pair")" "$(jq -r '.did' <<<"$pair")" "$type" "$content" \
    "$(jq -r '.early_ref' <<<"$pair")" "$(jq -r '.late_ref' <<<"$pair")" "$(jq -r '.own_side' <<<"$pair")"
}

negotiate_close() {
  local sid=$1 entry=$2
  negotiate_write "$sid" "$(jq -c '.early' <<<"$entry")" "$(jq -c '.late' <<<"$entry")" "$(jq -r '.thread.discussion_id' <<<"$entry")" closed '{}' \
    "$(jq -r '.early_ref // empty' <<<"$entry")" "$(jq -r '.late_ref // empty' <<<"$entry")" "$(jq -r '.own_side // empty' <<<"$entry")"
}

negotiate_clear_publishing() {
  state_known_update "$1" "$2" '.publishing = null' >/dev/null || dx_log warn "could not clear publishing of $1"
}

negotiate_apply_write() {
  local own=$1 own_record=$2 ops=$3 dref=$4 proposal_note_id=$5 doc file note_id rc
  doc=$(intent_ops_apply "$(jq -c '.doc' <<<"$own_record")" "$ops" "$dref" "$proposal_note_id") || return 3
  file=$(negotiate_body_file intent "$doc") || return 5
  note_id=$(jq -r '.note_id' <<<"$own_record")
  gitlab_note_update "$(jq -r '.project_id' <<<"$own")" "$(jq -r '.iid' <<<"$own")" "$note_id" "$file" >/dev/null
  rc=$?
  rm -f "$file"
  (( rc == 0 )) || return 5
}

negotiate_apply_finish() {
  local sid=$1 key=$2 own_ref=$3 config=$4 result feature rec_check now conflict own_rec ctx entry
  now=$(dx_now)
  local cwd
  cwd=$(state_read "$sid" 2>/dev/null | jq -r --arg r "$own_ref" '[.features[]? | select(.ref == $r) | .repos[0]][0] // empty' 2>/dev/null || true)
  [[ -n $cwd ]] || cwd=$PWD
  if ! result=$(check_once "$sid" --feature "$own_ref" --cwd "$cwd" 2>/dev/null) || [[ -z $result ]]; then
    negotiate_clear_publishing "$key" "$sid"
    return 0
  fi
  feature=$(jq -c --arg r "$own_ref" '[(.features // [])[] | select(.ref == $r)] | .[0] // null' <<<"$result")
  if [[ $feature == null ]]; then
    negotiate_clear_publishing "$key" "$sid"
    return 0
  fi
  rec_check=$(jq -r '.connection.last_full_scan_complete // false' <<<"$result")
  state_known_update "$key" "$sid" "$(state_known_merge_filter)
    | .publishing = null | .branch = \$b | .services = \$sv
    | (if \$rec then .checked_intent = \$ci | .last_success_check_at = \$now else . end)" \
    --argjson ev "$(jq -c '.conflicts | map({conflict_id, with, with_ref, resources, blocked_services, thread, found_at, source})' <<<"$feature")" --argjson cl '[]' \
    --arg b "$(jq -r '.branch' <<<"$feature")" --argjson sv "$(jq -c '.services' <<<"$feature")" --argjson rec "$rec_check" \
    --argjson ci "$(jq -c '.intent_version' <<<"$feature")" --arg now "$now" >/dev/null || negotiate_clear_publishing "$key" "$sid"
  while IFS= read -r conflict; do
    [[ -n $conflict ]] || continue
    [[ $(jq -r '.thread == null' <<<"$conflict") == true ]] || continue
    ctx=$(negotiate_context "$(jq -c '.early' <<<"$conflict")" "$(jq -c '.late' <<<"$conflict")" "$config" 2>/dev/null) || continue
    own_rec=$(jq -c --argjson f "$(jq -c '.feature' <<<"$feature")" 'if .early.feature == $f then .early else .late end' <<<"$ctx")
    entry=$(jq -c '{conflict_id, resources, early, late}' <<<"$conflict")
    negotiate_signal "$sid" "$own_rec" "$entry" "$ctx" >/dev/null || dx_log warn "could not signal conflict $(jq -r '.conflict_id' <<<"$conflict")"
  done < <(jq -c '.conflicts[]' <<<"$feature")
}

negotiate_apply_decision() {
  local sid=$1 conflict_id=$2 as_ref=${3:-} info pair own config context discussion thread own_side own_record own_ref early_ref dref ops statuses details key now content rc proposal_id
  info=$(negotiate_conflict_of "$sid" "$conflict_id" "$as_ref")
  rc=$?
  (( rc == 0 )) || return "$rc"
  [[ -n $info ]] || return 2
  pair=$(negotiate_pair_of "$info")
  [[ -n $pair ]] || return 3
  own=$(jq -c '.own' <<<"$info")
  key=$(dx_feature_key "$own")
  lock_require "$key" "$sid" || return 4
  config=$(config_load "$sid") || return 5
  context=$(negotiate_context "$(jq -c '.early' <<<"$pair")" "$(jq -c '.late' <<<"$pair")" "$config" "$(jq -r '.early_ref' <<<"$pair")" "$(jq -r '.late_ref' <<<"$pair")") || return 5
  discussion=$(scan_thread "$(jq -c '.early' <<<"$pair")" "$(jq -r '.did' <<<"$pair")") || return 5
  thread=$(protocol_replay "$discussion" "$context") || return 5
  if [[ $(jq -r '.state' <<<"$thread") != decided ]]; then
    dx_log error "thread of $conflict_id is not decided"
    return 3
  fi
  own_side=$(jq -r '.own_side' <<<"$pair")
  own_record=$(jq -c --arg s "$own_side" '.[$s]' <<<"$context")
  own_ref=$(jq -r '.ref' <<<"$own_record")
  early_ref=$(jq -r '.early.ref' <<<"$context")
  proposal_id=$(jq -r '.proposal_note_id' <<<"$thread")
  dref="$early_ref / $(jq -r '.discussion_id' <<<"$thread")"
  ops=$(intent_ops_for "$(jq -c '.proposal.intent_changes // []' <<<"$thread")" "$own_ref")
  printf '%s\n' "$ops"
  statuses=$(intent_ops_status "$own_record" "$ops" "$dref" "$proposal_id")
  if [[ $(jq -r 'any(.[]; .status == "conflict")' <<<"$statuses") == true ]]; then
    details=$(jq -r '[.[] | select(.status == "conflict") | "\(.op) \(.resource)"] | join("; ")' <<<"$statuses")
    content=$(jq -nc --arg d "$details" '{reason: "apply_conflict", details: $d}')
    negotiate_write "$sid" "$(jq -c '.early' <<<"$pair")" "$(jq -c '.late' <<<"$pair")" "$(jq -r '.did' <<<"$pair")" escalate "$content" \
      "$(jq -r '.early_ref' <<<"$pair")" "$(jq -r '.late_ref' <<<"$pair")" "$own_side" >/dev/null || return $?
    printf 'escalated\n'
    return 3
  fi
  if [[ $(jq -r 'all(.[]; .status == "done")' <<<"$statuses") == true ]]; then
    printf 'nothing_to_do\n'
    return 0
  fi
  negotiate_require_author "$own_record" || return $?
  now=$(dx_now)
  state_known_update "$key" "$sid" ".publishing = {pid: \$pid, started_at: \$at}" --argjson pid "$$" --arg at "$now" >/dev/null || return 5
  negotiate_apply_write "$own" "$own_record" "$ops" "$dref" "$proposal_id"
  rc=$?
  if (( rc != 0 )); then
    negotiate_clear_publishing "$key" "$sid"
    return "$rc"
  fi
  negotiate_apply_finish "$sid" "$key" "$own_ref" "$config"
  printf 'applied\n'
}

negotiate_parse_as() {
  NEGOTIATE_AS=
  NEGOTIATE_FILE=
  while (( $# > 0 )); do
    case $1 in
      --file) NEGOTIATE_FILE=${2:-}; shift 2 || return 1 ;;
      --as) NEGOTIATE_AS=${2:-}; shift 2 || return 1 ;;
      *) return 1 ;;
    esac
  done
}

cmd_msg() {
  local type=${1:-} conflict_id=${2:-}
  shift 2 2>/dev/null || return 1
  negotiate_parse_as "$@" || return 1
  [[ -n $type && -n $conflict_id ]] || return 1
  negotiate_post "$(dx_session_id)" "$type" "$conflict_id" "$NEGOTIATE_FILE" "$NEGOTIATE_AS"
}

cmd_decision_apply() {
  local conflict_id=${1:-}
  [[ -n $conflict_id ]] || return 1
  shift
  negotiate_parse_as "$@" || return 1
  negotiate_apply_decision "$(dx_session_id)" "$conflict_id" "$NEGOTIATE_AS"
}
