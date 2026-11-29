watcher_mem_path() {
  local home
  home=$(dx_home) || return 7
  printf '%s/run/%s.mem.json\n' "$home" "$1"
}

watcher_initial_mem() {
  jq -nc --arg sid "$1" --arg cwd "$2" '{
    sid: $sid, cwd: $cwd, scope: null, cache: {}, cursors: {}, processed: {}, last_poll: {}, quick_notify: {}, scan: null,
    last_scan_start: null, scan_pid: null, threads: {}, threads_stale: true, fetch_early: [], emitted: {}, last_sent: {}, seen_conflicts: {},
    last_msg: {}, prev_connection: null, abandoned_sent: {}, notify_conflicts: {}, notify_born: {}, own_keys: [], mrs: {}, mrs_scan: null, last_thread_poll: {},
    conflicts: {}, dead_loops: 0, flags: {no_access: false, offline: false}, last_full_scan_at: null, last_event_at: null, features_out: []}'
}

watcher_mem_load() {
  MEM=$(cat "$1")
}

watcher_mem_save() {
  printf '%s\n' "$MEM" | dx_atomic_write "$1"
}

wm() {
  local n=$#
  jq -c "${@:1:n-1}" "${!n}" <<<"$MEM"
}

wmr() {
  local n=$#
  jq -r "${@:1:n-1}" "${!n}" <<<"$MEM"
}

wset() {
  local filter=$1
  shift
  MEM=$(jq -c "$@" "$filter" <<<"$MEM")
}

watcher_due() {
  local last=$1 interval=$2 now age
  [[ -n $last && $last != null ]] || return 0
  now=$(dx_epoch "$(dx_now)") || return 0
  age=$((now - $(dx_epoch "$last")))
  (( age >= interval ))
}

watcher_age() {
  [[ -n $1 && $1 != null ]] || {
    printf '0\n'
    return 0
  }
  printf '%s\n' "$(( $(dx_epoch "$(dx_now)") - $(dx_epoch "$1") ))"
}

watcher_emit() {
  local event=$1 conflict=$2 ref=$3 extra=$4 owner_only=$5 lock=$6 dedupe=${7:-} key
  if [[ $owner_only == yes && $lock != owner ]]; then
    return 0
  fi
  key="$event|$conflict|$ref|$extra|$dedupe"
  if [[ $(wmr --arg k "$key" '.emitted[$k] // false' 2>/dev/null) == true ]]; then
    return 0
  fi
  inbox_send "$(inbox_format "$event" "$conflict" "$ref" "$extra")" || true
  wset '.emitted[$k] = true | .last_event_at = $n | .last_sent[$k] = $n' --arg k "$key" --arg n "$(dx_now)"
}

watcher_forget_emitted() {
  wset '.emitted |= with_entries(select(.key | startswith($p) | not))' --arg p "$1"
}

watcher_own_features() {
  local repos=$1 records=$2 broken=$3
  check_features_of_repos "$repos" "$records" "$broken" | jq -c '[.[] | select((.matches | length) == 1) | {feature: .matches[0].feature, ref: .matches[0].ref, repos: .repos}]'
}

watcher_records() {
  wm '[.cache[] | .record | select(. != null)]'
}

watcher_record_refresh() {
  local feature=$1 service=$2 config=$3 pid iid issue notes result
  pid=$(jq -r '.project_id' <<<"$feature")
  iid=$(jq -r '.iid' <<<"$feature")
  issue=$(gitlab_issue "$pid" "$iid") || return 5
  notes=$(gitlab_notes "$pid" "$iid") || return 5
  result=$(scan_issue_intents "$feature" "$service" "$issue" "$notes" "$config") || return 5
  jq -c '.records' <<<"$result"
}

watcher_service_of() {
  wmr --argjson p "$1" '[.scope.projects[]? | select(.id == $p)][0].name // empty'
}

watcher_apply_scan() {
  local result=$1 scope=$2 cache
  cache=$(state_merge_intents "$(wm '.cache')" "$result") || return 1
  wset '.cache = $c | .scan = ($r | del(.intents)) | .threads_stale = true | .scope = $s | .mrs_scan = null' --argjson c "$cache" --argjson r "$result" --argjson s "$scope"
  if [[ $(jq -r '.complete' <<<"$result") == true ]]; then
    printf '%s\n' "$scope" | state_scope_write
    wset '.last_full_scan_at = $t | .flags.no_access = false | .flags.offline = false' --arg t "$(jq -r '.finished_at' <<<"$result")"
  fi
  if [[ $(jq -r '.no_access' <<<"$result") == true ]]; then
    wset '.flags.no_access = true'
  fi
  if [[ $(jq '[.errors[] | select(.error == 10 or .error == 11)] | length' <<<"$result") -gt 0 ]]; then
    wset '.flags.offline = true'
  fi
}

watcher_run_scan() {
  local config=$1 scope scan rc
  wset '.last_scan_start = $t' --arg t "$(dx_now)"
  scope=$(scan_scope "$config" 2>/dev/null)
  rc=$?
  if (( rc != 0 )); then
    case $rc in
      12) wset '.flags.no_access = true' ;;
      2) dx_log error "scope setup error: duplicate service names in the Scope" ;;
      *) wset '.flags.offline = true' ;;
    esac
    return 1
  fi
  scan=$(scan_full "$config" "$scope")
  watcher_apply_scan "$scan" "$scope"
}

watcher_scan_background_start() {
  local config=$1 out
  out="$(dx_home)/run/$(wmr '.sid').scan.json"
  wset '.last_scan_start = $t' --arg t "$(dx_now)"
  (
    local scope scan
    scope=$(scan_scope "$config" 2>/dev/null) || exit 1
    scan=$(scan_full "$config" "$scope") || exit 1
    jq -nc --argjson s "$scope" --argjson r "$scan" '{scope: $s, result: $r}' | dx_atomic_write "$out"
  ) &
  wset '.scan_pid = $p' --argjson p "$!"
}

watcher_scan_background_collect() {
  local out pid data
  out="$(dx_home)/run/$(wmr '.sid').scan.json"
  pid=$(wmr '.scan_pid // empty')
  [[ -n $pid ]] || return 0
  if dx_pid_alive "$pid"; then
    return 0
  fi
  wait "$pid" 2>/dev/null || true
  wset '.scan_pid = null'
  if [[ -f $out ]]; then
    data=$(cat "$out")
    rm -f "$out"
    watcher_apply_scan "$(jq -c '.result' <<<"$data")" "$(jq -c '.scope' <<<"$data")"
  else
    wset '.flags.offline = true'
  fi
}

watcher_full_scan_step() {
  local config=$1 interval
  interval=$(jq -r '.full_scan_interval_s' <<<"$config")
  if [[ ${DECROSSING_TICK:-1} == 0 ]]; then
    if watcher_due "$(wmr '.last_scan_start')" "$interval"; then
      watcher_run_scan "$config" || true
    fi
    return 0
  fi
  watcher_scan_background_collect
  if [[ -z $(wmr '.scan_pid // empty') ]] && watcher_due "$(wmr '.last_scan_start')" "$interval"; then
    watcher_scan_background_start "$config"
  fi
}

watcher_merge_recs() {
  local recs=$1 now=$2
  wset '.cache = $c' --argjson c "$(state_merge_quick "$(wm '.cache')" "$recs" "$now")"
}

watcher_quick_poll() {
  local config=$1 own=$2 item feature key ref cursor result notes note id upd first marker now parsed doc sender svc recs overlap
  now=$(dx_now)
  overlap=$(jq -r '.quick_poll_overlap_s' <<<"$config")
  while IFS= read -r item; do
    [[ -n $item ]] || continue
    feature=$(jq -c '.feature' <<<"$item")
    key=$(check_key_of "$feature")
    ref=$(jq -r '.ref' <<<"$item")
    watcher_due "$(wmr --arg k "$key" '.last_poll[$k] // null')" "$(jq -r '.poll_own_issue_s' <<<"$config")" || continue
    cursor=$(wm --arg k "$key" '.cursors[$k] // null')
    result=$(DX_QUICK_POLL_OVERLAP_S=$overlap scan_quick "$feature" "$cursor")
    if [[ $(jq -r '.ok' <<<"$result") != true ]]; then
      case $(jq -r '.error' <<<"$result") in
        12) wset '.flags.no_access = true' ;;
        10|11) wset '.flags.offline = true' ;;
      esac
      continue
    fi
    wset '.last_poll[$k] = $t | .flags.no_access = false' --arg k "$key" --arg t "$now"
    first=false
    [[ $cursor == null ]] && first=true
    notes=$(jq -c '.notes' <<<"$result")
    while IFS= read -r note; do
      [[ -n $note ]] || continue
      id=$(jq -r '.id' <<<"$note")
      upd=$(jq -r '.updated_at' <<<"$note")
      if [[ $(wmr --arg k "$key" --arg p "$id|$upd" '(.processed[$k] // []) | index($p) != null') == true ]]; then
        continue
      fi
      wset '.processed[$k] = ((.processed[$k] // []) + [$p])' --arg k "$key" --arg p "$id|$upd"
      marker=$(jq -r '(.body // "") | split("\n")[0]' <<<"$note")
      if [[ $marker == '<!-- decross:notify -->' ]]; then
        wset '.quick_notify[$k] = (((.quick_notify[$k] // []) | map(select(.id != $n.id))) + [$n])' --arg k "$key" --argjson n "$note"
      fi
      [[ $first == true ]] && continue
      if [[ $marker == '<!-- intent'* ]]; then
        if recs=$(watcher_record_refresh "$feature" "${ref%#*}" "$config"); then
          watcher_merge_recs "$recs" "$now"
        fi
      elif [[ $marker == '<!-- decross:notify -->' ]]; then
        parsed=$(jq -r '.body' <<<"$note" | codec_note_parse "$(jq -r '.message_max_bytes' <<<"$config")")
        if [[ $(jq -r '.ok' <<<"$parsed") == true ]]; then
          doc=$(jq -c '.doc' <<<"$parsed")
          sender=$(jq -c '.sender' <<<"$doc")
          svc=$(watcher_service_of "$(jq -r '.project_id' <<<"$sender")")
          if [[ -n $svc ]] && recs=$(watcher_record_refresh "$sender" "$svc" "$config"); then
            watcher_merge_recs "$recs" "$now"
          fi
          wset '.notify_conflicts[$c] = true | .fetch_early += [{project_id: $t.project_id, iid: $t.iid}]
            | .notify_born[$k] = (((.notify_born[$k] // []) | map(select(.conflict_id != $c))) + [{conflict_id: $c, with: $s, with_ref: null, resources: [], blocked_services: ["*"], thread: $t, found_at: $n, source: "notify"}])' \
            --arg c "$(jq -r '.conflict_id' <<<"$doc")" --argjson t "$(jq -c '.thread' <<<"$doc")" --arg k "$key" --argjson s "$sender" --arg n "$now"
        fi
      fi
    done < <(jq -c '.[]' <<<"$notes")
    wset '.cursors[$k] = $c' --arg k "$key" --argjson c "$(jq -c '.cursor' <<<"$result")"
  done < <(jq -c '.[]' <<<"$own")
}

watcher_fetch_threads() {
  local keys=$1 fetched
  [[ $(jq 'length' <<<"$keys") -gt 0 ]] || return 0
  fetched=$(scan_pair_threads "$keys")
  wset '.threads = (.threads + ($f | with_entries(select(.value | type == "array"))))' --argjson f "$fetched"
}

watcher_thread_poll() {
  local config=$1 conflicts=$2 conflict key early did last interval since discussion
  while IFS= read -r conflict; do
    [[ -n $conflict ]] || continue
    did=$(jq -r '.thread.discussion_id // empty' <<<"$conflict")
    [[ -n $did ]] || continue
    early=$(jq -c '.early' <<<"$conflict")
    [[ $early != null ]] || continue
    case $(jq -r '.thread_state' <<<"$conflict") in
      closed|none|unknown) continue ;;
    esac
    key="$(check_key_of "$early")/$did"
    interval=$(jq -r '.poll_thread_s' <<<"$config")
    since=$(jq -r '.last_message.created_at // empty' <<<"$conflict")
    if [[ -n $since && $(watcher_age "$since") -ge $(jq -r '.thread_slowdown_after_s' <<<"$config") ]]; then
      interval=$(jq -r '.thread_slowdown_interval_s' <<<"$config")
    fi
    last=$(wmr --arg k "$key" '.last_thread_poll[$k] // null')
    watcher_due "$last" "$interval" || continue
    discussion=$(scan_thread "$early" "$did") || continue
    wset '.last_thread_poll[$k] = $t | .threads[$e] = (((.threads[$e] // []) | map(select(.id != $d.id))) + [$d])' \
      --arg k "$key" --arg t "$(dx_now)" --arg e "$(check_key_of "$early")" --argjson d "$discussion"
  done < <(jq -c '.[]' <<<"$conflicts")
}

watcher_entry_for() {
  jq -c '{conflict_id, early, late, resources: (.resources // []), thread: (.thread // null)}' <<<"$1"
}

watcher_record_by_feature() {
  check_record_of "$(watcher_records)" "$(check_key_of "$1")"
}

watcher_run_action() {
  local sid=$1 action=$2 kind entry rc
  kind=$(jq -r '.action' <<<"$action")
  entry=$(watcher_entry_for "$action")
  case $kind in
    open_thread)
      negotiate_open_thread "$sid" "$entry" "$(watcher_record_by_feature "$(jq -c '.early' <<<"$action")")" "$(watcher_record_by_feature "$(jq -c '.late' <<<"$action")")" >/dev/null || return 1
      wset '.fetch_early += [$e]' --argjson e "$(jq -c '.early' <<<"$action")"
      ;;
    notify)
      negotiate_notify "$sid" "$entry" "$(jq -c '.thread' <<<"$action")" >/dev/null || return 1
      local late notes
      late=$(jq -c '.late' <<<"$action")
      if notes=$(gitlab_notes "$(jq -r '.project_id' <<<"$late")" "$(jq -r '.iid' <<<"$late")"); then
        wset '.quick_notify[$k] = ($n | map(select(.system != true and ((.body // "") | split("\n")[0] == "<!-- decross:notify -->"))))' --arg k "$(check_key_of "$late")" --argjson n "$notes"
      fi
      ;;
    close)
      local err
      err=$(negotiate_close "$sid" "$entry" 2>&1 >/dev/null)
      rc=$?
      if (( rc == 3 )) && [[ $err == *after_closed* ]]; then
        return 0
      fi
      (( rc == 0 )) || return 1
      ;;
    ready)
      negotiate_write "$sid" "$(jq -c '.early' <<<"$action")" "$(jq -c '.late' <<<"$action")" "$(jq -r '.thread.discussion_id' <<<"$action")" ready '{}' >/dev/null || return 1
      wset '.fetch_early += [$e]' --argjson e "$(jq -c '.early' <<<"$action")"
      ;;
    *) return 0 ;;
  esac
  return 0
}

watcher_known_update() {
  local sid=$1 feature_out=$2 closable=$3 record_check=$4 repos=$5 key ev remotes
  key=$(check_key_of "$(jq -c '.feature' <<<"$feature_out")")
  ev=$(jq -c '.conflicts | map({conflict_id, with, with_ref, resources, blocked_services, thread, found_at, source})' <<<"$feature_out")
  remotes=$(jq -nc --argjson f "$feature_out" --argjson r "$repos" '[$r[] | select(.path as $p | $f.repos | index($p)) | select(.remote_path != null) | {remote_path, project_id, service}]')
  state_known_update "$key" "$sid" "$(state_known_merge_filter)
    | .ref = \$ref | .feature = \$f | .branch = \$b | .services = \$sv | .repo_remotes = \$rr
    | (if \$rec then .checked_intent = \$ci | .last_success_check_at = \$now else . end)" \
    --argjson ev "$ev" --argjson cl "$closable" --arg ref "$(jq -r '.ref' <<<"$feature_out")" --argjson f "$(jq -c '.feature' <<<"$feature_out")" \
    --arg b "$(jq -r '.branch' <<<"$feature_out")" --argjson sv "$(jq -c '.services' <<<"$feature_out")" --argjson rr "$remotes" \
    --argjson rec "$record_check" --argjson ci "$(jq -c '.intent_version' <<<"$feature_out")" --arg now "$(dx_now)" >/dev/null
}

watcher_late_notes() {
  jq -nc --argjson s "$(wm '.scan.notify_notes // {}')" --argjson q "$(wm '.quick_notify')" '
    (($s | keys) + ($q | keys) | unique) | map({key: ., value: ((($s[.] // []) + ($q[.] // [])) | unique_by(.id))}) | from_entries'
}

watcher_connection() {
  local config=$1 own=$2 polls inputs status
  polls=$(jq -c --argjson lp "$(wm '.last_poll')" 'map({("\(.feature.project_id)-\(.feature.iid)"): ($lp["\(.feature.project_id)-\(.feature.iid)"] // null)}) | add // {}' <<<"$own")
  inputs=$(jq -nc --argjson f "$(wm '.flags')" --argjson p "$polls" --argjson l "$(wm '.last_full_scan_at')" \
    '{no_access: $f.no_access, offline: $f.offline, own_polls: $p, last_full_scan_at: $l}')
  status=$(state_connection_status "$inputs" "$config")
  jq -nc --arg st "$status" --argjson m "$MEM" '{
    status: $st,
    last_quick_poll_ok_at: ([$m.last_poll[]?] | map(select(. != null)) | max),
    last_full_scan_at: $m.last_full_scan_at,
    last_full_scan_complete: ($m.scan.complete // false),
    last_full_scan_attempt_at: $m.last_scan_start,
    scan_errors: ($m.scan.errors // []),
    broken_intents: ($m.scan.broken // [])}'
}

watcher_write_state() {
  local sid=$1 config=$2 repos=$3 features=$4 connection=$5 unread
  unread=$(inbox_unread "$sid")
  jq -nc --arg sid "$sid" --arg now "$(dx_now)" --argjson pid "$$" --argjson paused "$(jq -c '.paused' <<<"$config")" --argjson cfg "$(check_hook_config "$config")" --argjson c "$connection" \
    --argjson u "$unread" --arg le "$(wmr '.last_event_at // empty')" --argjson r "$repos" --argjson f "$features" '
    {format: 1, session_id: $sid, written_at: $now, watcher_pid: $pid, paused: $paused, config: $cfg, connection: $c,
     notices: {unread: $u, last_event_at: (if $le == "" then null else $le end)}, repos: $r, features: $f}' | state_write "$sid"
}

watcher_overlay_features() {
  jq -c --argjson m "$MEM" '
    map(if .feature == null then . else
      ("\(.feature.project_id)-\(.feature.iid)") as $k
      | .last_own_poll_at = ($m.last_poll[$k] // null)
      | .last_thread_poll_at = ([$m.last_thread_poll[]?] | max)
      | .mrs_merged = ($m.mrs[$k] // false)
      | .conflicts |= map(.with_mrs_merged = ($m.mrs["\(.with.project_id)-\(.with.iid)"] // false))
      end)' <<<"$1"
}

watcher_mrs_step() {
  local features=$1 scope=$2 feature key rec merged item
  [[ $(wmr '.scan.complete // false') == true && $(wmr '.mrs_scan') == null ]] || return 0
  while IFS= read -r item; do
    [[ -n $item ]] || continue
    key=$(check_key_of "$item")
    rec=$(check_record_of "$(watcher_records)" "$key")
    [[ $rec != null && $(jq -r '.status' <<<"$rec") == active ]] || continue
    if merged=$(scan_feature_mrs_merged "$rec" "$scope" 2>/dev/null); then
      wset '.mrs[$k] = ($m == "true")' --arg k "$key" --arg m "$merged"
    fi
  done < <(jq -c '[.[] | select(.feature != null) | .feature, (.conflicts[].with)] | unique | .[]' <<<"$features")
  wset '.mrs_scan = $t' --arg t "$(dx_now)"
}

watcher_events() {
  local config=$1 features=$2 connection=$3 f conflict ref lock cid status prev side mylast mid pending lastpend reminder silent age key present
  reminder=$(jq -r '.reminder_s' <<<"$config")
  silent=$(jq -r '.other_side_timeout_s' <<<"$config")
  status=$(jq -r '.status' <<<"$connection")
  prev=$(wmr '.prev_connection // empty')
  if [[ -n $prev && $prev != "$status" ]]; then
    inbox_send "$(inbox_format CONNECTION_CHANGED "" "session" "status=$status")" || true
    wset '.last_event_at = $n' --arg n "$(dx_now)"
  fi
  wset '.prev_connection = $s' --arg s "$status"
  while IFS= read -r f; do
    [[ -n $f ]] || continue
    ref=$(jq -r '.ref // .ref_hint // "unknown"' <<<"$f")
    lock=$(jq -r '.lock' <<<"$f")
    case $(jq -r '.intent' <<<"$f") in
      broken) watcher_emit INTENT_BROKEN "" "$ref" "reason=$(jq -r '.broken_reason // "unknown"' <<<"$f")" yes owner "$(jq -r '.branch' <<<"$f")" ;;
      ambiguous)
        if [[ $(jq '.ambiguous_refs | unique | length' <<<"$f") -eq 1 ]]; then
          watcher_emit TWO_ACTIVE_INTENTS "" "$(jq -r '.ambiguous_refs[0]' <<<"$f")" "" yes owner ""
        fi
        ;;
    esac
    [[ $(jq -r '.feature != null' <<<"$f") == true ]] || continue
    key=$(check_key_of "$(jq -c '.feature' <<<"$f")")
    if [[ $lock == abandoned ]]; then
      local lpid
      lpid=$(jq -r '.pid // empty' "$(dx_home)/features/$key.lock/owner.json" 2>/dev/null)
      watcher_emit LOCK_ABANDONED "" "$ref" "pid=${lpid:-unknown}" no "$lock" ""
    fi
    while IFS= read -r conflict; do
      [[ -n $conflict ]] || continue
      cid=$(jq -r '.conflict_id' <<<"$conflict")
      if [[ $(wmr --arg k "$key|$cid" '.seen_conflicts[$k] // false') != true ]]; then
        watcher_emit CONFLICT_DETECTED "$cid" "$ref" "" no "$lock" ""
        wset '.seen_conflicts[$k] = true' --arg k "$key|$cid"
      fi
      [[ $lock == owner ]] || continue
      side=late
      [[ $(jq -r --argjson f "$(jq -c '.feature' <<<"$f")" '.early.project_id == $f.project_id and .early.iid == $f.iid' <<<"$conflict") == true ]] && side=early
      mid=$(jq -r '.last_message.note_id // 0' <<<"$conflict")
      mylast=$(wmr --arg c "$cid" '.last_msg[$c] // empty')
      if [[ -z $mylast ]]; then
        wset '.last_msg[$c] = $n' --arg c "$cid" --argjson n "$mid"
      elif (( mid > mylast )); then
        if [[ $(jq -r '.last_message.side' <<<"$conflict") != "$side" ]]; then
          watcher_emit MESSAGE_RECEIVED "$cid" "$ref" "type=$(jq -r '.last_message.type' <<<"$conflict")" yes "$lock" "$mid"
        fi
        wset '.last_msg[$c] = $n' --arg c "$cid" --argjson n "$mid"
      fi
      pending=$(jq -r '.pending' <<<"$conflict")
      lastpend=$(wmr --arg c "$cid" '.last_pending[$c] // empty')
      if [[ $lastpend != "$pending" ]]; then
        watcher_forget_emitted "PENDING_ACTION|$cid|"
        wset '.last_pending[$c] = $p' --arg c "$cid" --arg p "$pending"
      fi
      case $pending in
        choose|propose|reply|confirm|settle|apply_decision)
          local pkey lastsent
          pkey="PENDING_ACTION|$cid|$ref|action=$pending|$(jq -r '.thread_state' <<<"$conflict")"
          lastsent=$(wmr --arg k "$pkey" '.last_sent[$k] // empty')
          if [[ -n $lastsent && $(watcher_age "$lastsent") -ge $reminder ]]; then
            wset 'del(.emitted[$k])' --arg k "$pkey"
          fi
          watcher_emit PENDING_ACTION "$cid" "$ref" "action=$pending" yes "$lock" "$(jq -r '.thread_state' <<<"$conflict")"
          ;;
        wait)
          age=$(watcher_age "$(jq -r '.last_message.created_at // empty' <<<"$conflict")")
          if [[ -n $(jq -r '.last_message.created_at // empty' <<<"$conflict") ]] && (( age >= silent )) && [[ $(jq -r '.thread_state' <<<"$conflict") != closed ]]; then
            watcher_emit OTHER_SIDE_SILENT "$cid" "$ref" "" yes "$lock" "$mid"
          fi
          ;;
      esac
    done < <(jq -c '.conflicts[]' <<<"$f")
    if [[ $lock == owner ]]; then
      while IFS= read -r k2; do
        [[ -n $k2 ]] || continue
        cid=${k2#*|}
        present=$(jq -r --arg c "$cid" 'any(.conflicts[]; .conflict_id == $c)' <<<"$f")
        if [[ $present != true ]]; then
          watcher_emit CONFLICT_CLOSED "$cid" "$ref" "" yes "$lock" ""
          wset 'del(.seen_conflicts[$k])' --arg k "$k2"
        fi
      done < <(wm --arg k "$key|" '.seen_conflicts | keys[] | select(startswith($k))' | jq -r '.')
      if [[ $(wmr --arg k "$key" '.mrs[$k] // false') == true ]]; then
        watcher_emit MRS_MERGED "" "$ref" "" yes "$lock" ""
      fi
    fi
  done < <(jq -c '.[]' <<<"$features")
}

watcher_cycle() {
  local first=$1 sid cwd config repos scope own records locks key item lockst res broken known_map='{}' early_keys
  local input ev features action wrote closable_map='{}' now connection need_fetch own_keys ref
  sid=$(wmr '.sid')
  cwd=$(wmr '.cwd')
  config=$(config_load "$sid") || return 1
  now=$(dx_now)
  if inbox_alive; then
    wset '.dead_loops = 0'
  else
    wset '.dead_loops += 1'
    if [[ $(wmr '.dead_loops') -ge 3 ]]; then
      return 9
    fi
  fi
  if [[ $(jq -r '.paused' <<<"$config") == true ]]; then
    watcher_write_state "$sid" "$config" '[]' '[]' "$(watcher_connection "$config" '[]')"
    return 0
  fi
  if [[ $first == true ]]; then
    watcher_run_scan "$config" || true
  else
    watcher_full_scan_step "$config"
  fi
  scope=$(wm '.scope')
  repos=$(check_resolve_repos "$cwd" null "$config")
  if [[ $first == true && $scope != null ]]; then
    repos=$(check_resolve_repos "$cwd" "$scope" "$config")
  fi
  records=$(watcher_records)
  broken=$(wm '.scan.broken // []')
  own=$(watcher_own_features "$repos" "$records" "$broken")
  own_keys=$(jq -c 'map("\(.feature.project_id)-\(.feature.iid)")' <<<"$own")
  while IFS= read -r key; do
    [[ -n $key ]] || continue
    if [[ $(jq -r --arg k "$key" 'index($k) == null' <<<"$own_keys") == true ]]; then
      lock_release "$key" "$sid" 2>/dev/null || true
      wset 'del(.cursors[$k]) | del(.last_poll[$k]) | del(.processed[$k])' --arg k "$key"
    fi
  done < <(wm '.own_keys[]?' | jq -r '.')
  wset '.own_keys = $k' --argjson k "$own_keys"
  locks='{}'
  while IFS= read -r item; do
    [[ -n $item ]] || continue
    key=$(check_key_of "$(jq -c '.feature' <<<"$item")")
    ref=$(jq -r '.ref' <<<"$item")
    lockst=$(lock_status "$key" "$sid")
    if [[ $lockst != owner ]]; then
      res=$(lock_acquire "$key" "$sid" "$$" 2>/dev/null) || true
      case $res in
        acquired|mine) lockst=owner ;;
        abandoned) lockst=abandoned ;;
        *) lockst=$(lock_status "$key" "$sid") ;;
      esac
    fi
    locks=$(jq -c --arg k "$key" --arg l "$lockst" '. + {($k): $l}' <<<"$locks")
  done < <(jq -c '.[]' <<<"$own")
  watcher_quick_poll "$config" "$own"
  records=$(watcher_records)
  if [[ $(wmr '.scan == null') == true ]]; then
    features=$(check_offline_features "$repos" "$sid" "$config")
    connection=$(watcher_connection "$config" "$own")
    wset '.features_out = $f' --argjson f "$features"
    watcher_events "$config" "$features" "$connection"
    watcher_write_state "$sid" "$config" "$repos" "$features" "$connection"
    return 0
  fi
  while IFS= read -r key; do
    [[ -n $key ]] || continue
    known_map=$(jq -c --arg k "$key" --argjson d "$(state_known_read "$key")" --argjson p "$(wm --arg k "$key" '((.conflicts[$k] // []) + (.notify_born[$k] // [])) | map({conflict_id, with, with_ref, resources, blocked_services, thread, found_at, source})')" '
      . + {($k): ($d | .conflicts = (.conflicts + [$p[] | select(.conflict_id as $i | ($d.conflicts | map(.conflict_id) | index($i)) | not)]))}' <<<"$known_map")
  done < <(jq -r '.[]' <<<"$own_keys")
  need_fetch=$(wm '.fetch_early | unique_by([.project_id, .iid])')
  watcher_thread_poll "$config" "$(wm '[.conflicts[] | .[]]')"
  input=$(jq -nc --arg now "$now" --argjson c "$config" --arg sid "$sid" --argjson r "$repos" --argjson i "$(wm '.cache')" --argjson s "$(wm '.scan')" \
    --argjson t "$(wm '.threads')" --argjson n "$(watcher_late_notes)" --argjson k "$known_map" --argjson l "$locks" --argjson ni "$(wm '.notify_conflicts | keys')" \
    '{now: $now, config: $c, session_id: $sid, repos: $r, intents: $i, scan: $s, threads: $t, late_notes: $n, known: $k, locks: $l, notify_ids: $ni}')
  ev=$(check_evaluate "$input")
  if [[ $(wmr '.threads_stale') == true ]]; then
    early_keys=$(jq -c --argjson k "$known_map" '([.features[].conflicts[] | .early | select(. != null)] + [$k | to_entries[] | .value.conflicts[] | select(.thread != null) | {project_id: .thread.project_id, iid: .thread.iid}]) | unique_by([.project_id, .iid])' <<<"$ev")
    need_fetch=$(jq -c --argjson a "$early_keys" '. + $a | unique_by([.project_id, .iid])' <<<"$need_fetch")
  fi
  local fetch_actions
  fetch_actions=$(jq -c '[.actions[] | select(.action == "fetch_threads") | .early] | unique_by([.project_id, .iid])' <<<"$ev")
  need_fetch=$(jq -c --argjson a "$fetch_actions" '. + $a | unique_by([.project_id, .iid])' <<<"$need_fetch")
  if [[ $(jq 'length' <<<"$need_fetch") -gt 0 ]]; then
    watcher_fetch_threads "$need_fetch"
    wset '.fetch_early = [] | .threads_stale = false'
    input=$(jq -c --argjson t "$(wm '.threads')" '.threads = $t' <<<"$input")
    ev=$(check_evaluate "$input")
  fi
  closable_map='{}'
  local round=0
  while (( round < 3 )); do
    wrote=false
    dx_log debug "round $round actions: $(jq -c '[.actions[].action]' <<<"$ev")"
    while IFS= read -r action; do
      [[ -n $action ]] || continue
      case $(jq -r '.action' <<<"$action") in
        open_thread|notify|close|ready)
          if watcher_run_action "$sid" "$action"; then
            wrote=true
            if [[ $(jq -r '.action' <<<"$action") == close ]]; then
              closable_map=$(jq -c --arg k "$(check_key_of "$(jq -c '.feature' <<<"$action")")" --arg c "$(jq -r '.conflict_id' <<<"$action")" '.[$k] += [$c]' <<<"$closable_map")
            fi
          fi
          ;;
      esac
    done < <(jq -c '.actions[]' <<<"$ev")
    [[ $wrote == true ]] || break
    need_fetch=$(wm '.fetch_early | unique_by([.project_id, .iid])')
    watcher_fetch_threads "$need_fetch"
    wset '.fetch_early = []'
    input=$(jq -c --argjson t "$(wm '.threads')" --argjson n "$(watcher_late_notes)" '.threads = $t | .late_notes = $n' <<<"$input")
    ev=$(check_evaluate "$input")
    round=$((round + 1))
  done
  features=$(jq -c '.features' <<<"$ev")
  local recorded='[]'
  while IFS= read -r item; do
    [[ -n $item ]] || continue
    key=$(check_key_of "$(jq -c '.feature' <<<"$item")")
    if [[ $(jq -r --arg k "$key" '.[$k] // "none"' <<<"$locks") == owner ]]; then
      local rc_flag=false
      if [[ $(jq -r --arg k "$key" '[.actions[] | select(.action == "record_check") | .feature | "\(.project_id)-\(.iid)"] | index($k) != null' <<<"$ev") == true ]]; then
        rc_flag=true
      fi
      if watcher_known_update "$sid" "$item" "$(jq -c --arg k "$key" '.[$k] // []' <<<"$closable_map")" "$rc_flag" "$repos"; then
        [[ $rc_flag == true ]] && recorded=$(jq -c --arg k "$key" '. + [$k]' <<<"$recorded")
      else
        dx_log warn "known conflicts update failed for $key"
      fi
    fi
    wset '.conflicts[$k] = $c' --arg k "$key" --argjson c "$(jq -c '.conflicts' <<<"$item")"
  done < <(jq -c '.[] | select(.feature != null)' <<<"$features")
  wset '.notify_born |= with_entries(.value |= map(select(.found_at > ($m.scan.started_at // "") or ($m.scan.complete != true))))' --argjson m "$MEM"
  watcher_mrs_step "$features" "$scope"
  features=$(jq -c --argjson r "$recorded" 'map(if .feature != null and (("\(.feature.project_id)-\(.feature.iid)") as $k | $r | index($k)) then .never_checked = false | .checked_intent = .intent_version else . end)' <<<"$features")
  features=$(watcher_overlay_features "$features")
  repos=$(jq -c '.repos' <<<"$ev")
  connection=$(watcher_connection "$config" "$own")
  watcher_events "$config" "$features" "$connection"
  watcher_write_state "$sid" "$config" "$repos" "$features" "$connection"
  return 0
}

watcher_init() {
  local sid=$1 cwd=$2 home mem other
  home=$(dx_home) || return 7
  other=$(jq -r '.pid // empty' "$home/run/$sid.json" 2>/dev/null || true)
  if [[ -n $other && $other != "$$" ]] && dx_pid_alive "$other"; then
    return 10
  fi
  mem=$(watcher_mem_path "$sid")
  DX_LOG_FILE="$home/log/$sid.log"
  export DX_LOG_FILE
  if [[ -f $DX_LOG_FILE && $(wc -c < "$DX_LOG_FILE") -gt 1048576 ]]; then
    : > "$DX_LOG_FILE"
  fi
  export DECROSSING_SESSION_ID=$sid
  DX_WATCHER_SOCKET=${DX_WATCHER_SOCKET:-${CLAUDE_CODE_MESSAGING_SOCKET:-}}
  DX_WATCHER_TOKEN=${DX_WATCHER_TOKEN:-${CLAUDE_CODE_MESSAGING_TOKEN:-}}
  unset CLAUDE_CODE_MESSAGING_TOKEN
  export DX_WATCHER_SOCKET
  jq -nc --arg s "$sid" --argjson p "$$" --arg c "$cwd" --arg t "$(dx_now)" '{session_id: $s, pid: $p, cwd: $c, started_at: $t}' | dx_atomic_write "$home/run/$sid.json"
  MEM=$(watcher_initial_mem "$sid" "$cwd")
  watcher_mem_save "$mem"
  WATCHER_MEMFILE=$mem
  watcher_cycle true
  local rc=$?
  watcher_mem_save "$mem"
  return $rc
}

watcher_loop_once() {
  local mem=$1 rc
  watcher_mem_load "$mem"
  watcher_cycle false
  rc=$?
  watcher_mem_save "$mem"
  return $rc
}

watcher_cleanup() {
  local sid=$1 home dir key
  home=$(dx_home) || return 0
  for dir in "$home"/features/*.lock; do
    [[ -d $dir ]] || continue
    if [[ $(jq -r '.session_id // empty' "$dir/owner.json" 2>/dev/null) == "$sid" ]]; then
      key=$(basename "$dir" .lock)
      lock_release "$key" "$sid" 2>/dev/null || true
    fi
  done
  rm -f "$home/run/$sid.json" "$home/run/$sid.mem.json" "$home/run/$sid.scan.json"
}

watcher_run() {
  local sid='' cwd=$PWD cycles='' n=0 rc
  while (( $# > 0 )); do
    case $1 in
      --session) sid=${2:-}; shift 2 || return 1 ;;
      --cwd) cwd=${2:-}; shift 2 || return 1 ;;
      --cycles) cycles=${2:-}; shift 2 || return 1 ;;
      *) return 1 ;;
    esac
  done
  [[ -n $sid ]] || return 1
  WATCHER_SID=$sid
  renice -n 10 -p $$ >/dev/null 2>&1
  trap 'exit 0' TERM INT
  trap 'watcher_cleanup "$WATCHER_SID"' EXIT
  watcher_init "$sid" "$cwd"
  rc=$?
  if (( rc == 10 )); then
    trap - EXIT
    return 0
  fi
  while (( rc != 9 )); do
    if [[ -n $cycles ]] && (( n >= cycles )); then
      break
    fi
    sleep "${DECROSSING_TICK:-1}"
    watcher_loop_once "$WATCHER_MEMFILE"
    rc=$?
    n=$((n + 1))
  done
  return 0
}

cmd_watcher() {
  local sub=${1:-} sid root
  shift || true
  case $sub in
    run) watcher_run "$@" ;;
    start)
      sid=$(dx_session_id) || return 4
      root=${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
      nohup "$root/bin/decrossing" watcher run --session "$sid" --cwd "$PWD" </dev/null >> "$(dx_home)/log/$sid.log" 2>&1 &
      ;;
    *) return 1 ;;
  esac
}
