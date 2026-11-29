check_hook_config() {
  jq -c '{paused, scope_empty: ((.scope.groups | length) == 0 and (.scope.projects | length) == 0), hook_mode, push_check, branch_pattern, state_max_age_s, hook_fallback_min_interval_s, bash_allow, block_mode}' <<<"$1"
}

check_submodule_paths() {
  local top=$1 line path
  git -C "$top" submodule status --recursive 2>/dev/null | while IFS= read -r line; do
    [[ ${line:0:1} == '-' ]] && continue
    path=${line:1}
    path=${path#* }
    path=${path%% (*}
    printf '%s\n' "$path"
  done
}

check_repo_entry() {
  local repo=$1 scope=$2 snapshot=$3 config=$4 branch iid remote rpath project pattern
  branch=$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null || true)
  pattern=$(jq -r '.branch_pattern // "^(?:[\\w-]+/)?(\\d+)-"' <<<"$config")
  iid=null
  if [[ -n $branch ]]; then
    iid=$(dx_regex_group1 "$pattern" "$branch" 2>/dev/null || true)
    [[ $iid =~ ^[0-9]+$ ]] || iid=null
  fi
  remote=$(git -C "$repo" remote get-url origin 2>/dev/null || true)
  rpath=$(scan_remote_path "$remote" 2>/dev/null || true)
  project=$(scan_repo_project "$repo" "$scope" "$snapshot")
  jq -nc --arg p "$repo" --argjson pr "$project" --arg b "$branch" --argjson i "$iid" --arg r "$rpath" \
    '{path: $p, project_id: $pr.project_id, service: $pr.service, in_scope: $pr.in_scope, branch: $b, branch_iid: $i, remote_path: (if $r == "" then null else $r end), feature: null}'
}

check_resolve_repos() {
  local cwd=$1 scope=${2:-null} config=$3 top snapshot sub
  local repos='[]'
  [[ -n $scope ]] || scope=null
  top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || {
    printf '[]\n'
    return 0
  }
  snapshot=$(state_scope_read)
  repos=$(jq -c --argjson e "$(check_repo_entry "$top" "$scope" "$snapshot" "$config")" '. + [$e]' <<<"$repos")
  while IFS= read -r sub; do
    [[ -n $sub ]] || continue
    repos=$(jq -c --argjson e "$(check_repo_entry "$top/$sub" "$scope" "$snapshot" "$config")" '. + [$e]' <<<"$repos")
  done < <(check_submodule_paths "$top")
  printf '%s\n' "$repos"
}

check_key_of() {
  jq -r '"\(.project_id)-\(.iid)"' <<<"$1"
}

check_record_of() {
  jq -c --arg k "$2" '[.[] | select("\(.feature.project_id)-\(.feature.iid)" == $k)] | .[0] // null' <<<"$1"
}

check_ctx() {
  local early=$1 late=$2 records=$3 config=$4
  jq -nc --argjson e "$(check_record_of "$records" "$(check_key_of "$early")")" --argjson l "$(check_record_of "$records" "$(check_key_of "$late")")" --argjson c "$config" \
    '{early: $e, late: $l, config: $c}'
}

check_side_ops() {
  local ctx=$1 side=$2 thread=$3 record ref changes ops
  record=$(jq -c --arg s "$side" '.[$s]' <<<"$ctx")
  [[ $record != null ]] || {
    printf '[]\n'
    return 0
  }
  [[ $(jq -r '.state' <<<"$thread") == decided ]] || {
    printf '[]\n'
    return 0
  }
  ref=$(jq -r '.ref' <<<"$record")
  changes=$(jq -c '.proposal.intent_changes // []' <<<"$thread")
  ops=$(intent_ops_for "$changes" "$ref")
  intent_ops_status "$record" "$ops" "$(jq -r '.early.ref // "?"' <<<"$ctx") / $(jq -r '.discussion_id' <<<"$thread")" "$(jq -r '.proposal_note_id' <<<"$thread")"
}

check_features_of_repos() {
  jq -c --argjson recs "$2" --argjson broken "$3" '
    [.[] | select(.branch_iid != null and .in_scope != false)]
    | group_by(.branch)
    | map(. as $g | $g[0].branch as $b | $g[0].branch_iid as $iid
        | ([$recs[] | select(.status == "active" and .branch == $b)]) as $m
        | {branch: $b, branch_iid: $iid, repos: ($g | map(.path)), repo_services: ($g | map(.service) | map(select(. != null)) | unique),
           matches: $m,
           broken: ([$broken[] | select(.ref == (($g[0].service // "") + "#" + ($iid | tostring)))] | .[0] // null)})' <<<"$1"
}

check_evaluate() {
  local input=$1 config records now scan complete started own_scan
  config=$(jq -c '.config' <<<"$input")
  now=$(jq -r '.now' <<<"$input")
  scan=$(jq -c '.scan' <<<"$input")
  complete=$(jq -r '.complete // false' <<<"$scan")
  started=$(jq -r '.started_at // ""' <<<"$scan")
  own_scan=$(jq -r '.own_scan // false' <<<"$input")
  records=$(jq -c '[.intents // {} | .[] | .record | select(. != null)]' <<<"$input")
  local repos groups group out_features='[]' actions='[]' out_repos
  repos=$(jq -c '.repos // []' <<<"$input")
  groups=$(check_features_of_repos "$repos" "$records" "$(jq -c '.scan.broken // []' <<<"$input")")
  out_repos=$repos
  while IFS= read -r group; do
    [[ -n $group ]] || continue
    local nmatch branch iid repo_paths services intent feature ref key lock known record
    nmatch=$(jq '.matches | length' <<<"$group")
    branch=$(jq -r '.branch' <<<"$group")
    iid=$(jq -r '.branch_iid' <<<"$group")
    repo_paths=$(jq -c '.repos' <<<"$group")
    if (( nmatch == 0 )); then
      intent=missing
      if [[ $(jq -r '.broken != null' <<<"$group") == true ]]; then
        intent=broken
      fi
      out_features=$(jq -c --arg b "$branch" --arg i "$intent" --argjson r "$repo_paths" --argjson g "$group" '. + [{
        feature: null, ref: null, ref_hint: ($g.repo_services[0] // null | if . == null then null else "\(.)#\($g.branch_iid)" end), branch: $b, repos: $r, services: $g.repo_services,
        intent: $i, broken_reason: ($g.broken.reason // null), intent_version: null, checked_intent: null, never_checked: true, lock: "none",
        last_own_poll_at: null, last_thread_poll_at: null, mrs_merged: false, conflicts: []}]' <<<"$out_features")
      continue
    fi
    if (( nmatch > 1 )); then
      out_features=$(jq -c --arg b "$branch" --argjson r "$repo_paths" --argjson g "$group" '. + [{
        feature: null, ref: null, ambiguous_refs: ($g.matches | map(.ref)), branch: $b, repos: $r, services: $g.repo_services,
        intent: "ambiguous", intent_version: null, checked_intent: null, never_checked: true, lock: "none",
        last_own_poll_at: null, last_thread_poll_at: null, mrs_merged: false, conflicts: []}]' <<<"$out_features")
      continue
    fi
    record=$(jq -c '.matches[0]' <<<"$group")
    feature=$(jq -c '.feature' <<<"$record")
    ref=$(jq -r '.ref' <<<"$record")
    key=$(check_key_of "$feature")
    lock=$(jq -r --arg k "$key" '.locks[$k] // "none"' <<<"$input")
    known=$(jq -c --arg k "$key" '.known[$k] // null' <<<"$input")
    [[ $known != null ]] || known=$(state_known_default "$key")
    local pairs pair conflicts='[]'
    pairs=$(compare_feature "$feature" "$records" "$config")
    local current_ids
    current_ids=$(jq -c 'map(.conflict_id)' <<<"$pairs")
    while IFS= read -r pair; do
      [[ -n $pair ]] || continue
      local cid early late with with_rec side ctx tkey discussions found thread tstate pending found_at source ops_me thread_ref lastmsg
      cid=$(jq -r '.conflict_id' <<<"$pair")
      early=$(jq -c '.early' <<<"$pair")
      late=$(jq -c '.late' <<<"$pair")
      if [[ $(jq -r --argjson f "$feature" '.early.project_id == $f.project_id and .early.iid == $f.iid' <<<"$pair") == true ]]; then
        side=early
        with=$late
      else
        side=late
        with=$early
      fi
      with_rec=$(check_record_of "$records" "$(check_key_of "$with")")
      ctx=$(check_ctx "$early" "$late" "$records" "$config")
      tkey=$(check_key_of "$early")
      discussions=$(jq -c --arg k "$tkey" '.threads[$k] // null' <<<"$input")
      thread=null
      tstate=unknown
      pending="wait"
      thread_ref=null
      lastmsg=null
      if [[ $discussions != null && $(jq -r 'type == "array"' <<<"$discussions") == true ]]; then
        if found=$(protocol_find_thread "$discussions" "$cid" "$early" "$late" "$ctx"); then
          thread=$(jq -c '.thread' <<<"$found")
          if [[ $thread == null ]]; then
            tstate=none
            pending="wait"
            if [[ $lock == owner ]]; then
              actions=$(jq -c --argjson f "$feature" --arg c "$cid" --argjson e "$early" --argjson l "$late" --argjson r "$(jq -c '.resources' <<<"$pair")" \
                '. + [{action: "open_thread", feature: $f, conflict_id: $c, early: $e, late: $l, resources: $r}]' <<<"$actions")
            fi
          else
            tstate=$(jq -r '.state' <<<"$thread")
            lastmsg=$(jq -c '.messages | last | {note_id, type, side, created_at}' <<<"$thread")
            ops_me=$(check_side_ops "$ctx" "$side" "$thread")
            pending=$(protocol_pending "$thread" "$side" "$ops_me" "$config")
            thread_ref=$(jq -nc --argjson e "$early" --argjson t "$thread" '{project_id: $e.project_id, iid: $e.iid, discussion_id: $t.discussion_id}')
            local late_notes
            late_notes=$(jq -c --arg k "$(check_key_of "$late")" '.late_notes[$k] // null' <<<"$input")
            if [[ $lock == owner && $complete == true && $late_notes != null ]]; then
              if ! protocol_notify_ok "$late_notes" "$cid" "$thread_ref" "$ctx"; then
                actions=$(jq -c --argjson f "$feature" --arg c "$cid" --argjson t "$thread_ref" --argjson e "$early" --argjson l "$late" \
                  '. + [{action: "notify", feature: $f, conflict_id: $c, thread: $t, early: $e, late: $l}]' <<<"$actions")
              fi
            fi
            if [[ $lock == owner && $pending == choose && $(jq -r '.config.auto_mode // false' <<<"$input") == true ]]; then
              actions=$(jq -c --argjson f "$feature" --arg c "$cid" --argjson t "$thread_ref" --argjson e "$early" --argjson l "$late" '. + [{action: "ready", feature: $f, conflict_id: $c, thread: $t, early: $e, late: $l}]' <<<"$actions")
            fi
          fi
        elif [[ $lock == owner ]]; then
          actions=$(jq -c --argjson f "$feature" --argjson e "$early" '. + [{action: "fetch_threads", feature: $f, early: $e}]' <<<"$actions")
        fi
      else
        if [[ $lock == owner ]]; then
          actions=$(jq -c --argjson f "$feature" --argjson e "$early" '. + [{action: "fetch_threads", feature: $f, early: $e}]' <<<"$actions")
        fi
      fi
      found_at=$(jq -r --arg c "$cid" --arg n "$now" '[.conflicts[] | select(.conflict_id == $c)][0].found_at // $n' <<<"$known")
      source=$(jq -r --arg c "$cid" --argjson ni "$(jq -c '.notify_ids // []' <<<"$input")" '[.conflicts[] | select(.conflict_id == $c)][0].source // (if ($ni | index($c)) != null then "notify" else "full" end)' <<<"$known")
      conflicts=$(jq -c --argjson p "$pair" --arg cid "$cid" --argjson with "$with" --argjson wr "$with_rec" --arg fk "$key" \
        --argjson thread "$thread" --argjson tref "$thread_ref" --argjson lm "$lastmsg" --arg ts "$tstate" --arg pend "$pending" --arg fa "$found_at" --arg src "$source" '
        . + [{
          conflict_id: $cid, with: $with, with_ref: ($wr.ref // null), with_branch: ($wr.branch // null), with_author: ($wr.author.name // null), with_mrs_merged: false,
          resources: $p.resources, entries: ($p.entries | map({resource, mine: .a, theirs: .b})),
          blocked_services: ($p.blocked[$fk] // []), thread: (if $tref == null then null else $tref end), thread_state: $ts, pending: $pend,
          found_at: $fa, source: $src, early: $p.early, late: $p.late, last_message: $lm}]' <<<"$conflicts")
    done < <(jq -c '.[]' <<<"$pairs")
    local kc
    while IFS= read -r kc; do
      [[ -n $kc ]] || continue
      local kcid kwith kthread kearly klate kdisc kctx kfound kthread_rec kstate kpending kside ops_e ops_l contested synth kfound_at closable kwith_rec klm kunknown
      kcid=$(jq -r '.conflict_id' <<<"$kc")
      if [[ $(jq -r --arg c "$kcid" 'index($c) != null' <<<"$current_ids") == true ]]; then
        continue
      fi
      kwith=$(jq -c '.with' <<<"$kc")
      kthread=$(jq -c '.thread' <<<"$kc")
      kwith_rec=$(check_record_of "$records" "$(check_key_of "$kwith")")
      kfound_at=$(jq -r '.found_at' <<<"$kc")
      kearly=null
      klate=null
      kside=early
      if [[ $kthread != null ]]; then
        kearly=$(jq -c '{project_id, iid}' <<<"$kthread")
        if [[ $(jq -r --argjson f "$feature" '.project_id == $f.project_id and .iid == $f.iid' <<<"$kearly") == true ]]; then
          klate=$kwith
          kside=early
        else
          klate=$feature
          kside=late
        fi
      fi
      kstate=unknown
      kpending="wait"
      klm=null
      kthread_rec=null
      closable=false
      if [[ $kthread != null ]]; then
        kdisc=$(jq -c --arg k "$(check_key_of "$kearly")" '.threads[$k] // null' <<<"$input")
        if [[ $kdisc != null && $(jq -r 'type == "array"' <<<"$kdisc") == true ]]; then
          kctx=$(check_ctx "$kearly" "$klate" "$records" "$config")
          kunknown=0
          if kfound=$(protocol_find_thread "$kdisc" "$kcid" "$kearly" "$klate" "$kctx"); then
            kthread_rec=$(jq -c '.thread' <<<"$kfound")
            if [[ $kthread_rec == null ]]; then
              if [[ $(jq -r --arg d "$(jq -r '.discussion_id // ""' <<<"$kthread")" '.closed | index($d) != null' <<<"$kfound") == true ]]; then
                synth=$(jq -nc --argjson r "$(jq -c '.resources' <<<"$kc")" '{state: "none", resources: $r}')
                ops_e='[]'
                ops_l='[]'
                kstate=none
              else
                kunknown=1
              fi
            else
              synth=$kthread_rec
              kstate=$(jq -r '.state' <<<"$kthread_rec")
              klm=$(jq -c '.messages | last | {note_id, type, side, created_at}' <<<"$kthread_rec")
              ops_e=$(check_side_ops "$kctx" early "$kthread_rec")
              ops_l=$(check_side_ops "$kctx" late "$kthread_rec")
              kpending=$(protocol_pending "$kthread_rec" "$kside" "$(check_side_ops "$kctx" "$kside" "$kthread_rec")" "$config")
            fi
          else
            kunknown=1
          fi
          if (( kunknown )); then
            if [[ $lock == owner ]]; then
              actions=$(jq -c --argjson f "$feature" --argjson e "$kearly" '. + [{action: "fetch_threads", feature: $f, early: $e}]' <<<"$actions")
            fi
          else
            contested=$(jq -c --arg w "$(check_key_of "$kwith")" '[.[] | select(((.early | "\(.project_id)-\(.iid)") == $w) or ((.late | "\(.project_id)-\(.iid)") == $w))] | (.[0].resources // [])' <<<"$pairs")
            if protocol_may_close "$synth" "$contested" "$ops_e" "$ops_l" "$(jq -nc --argjson c "$complete" --arg s "$started" '{complete: $c, started_at: $s}')" "$kfound_at"; then
              closable=true
            fi
          fi
        else
          if [[ $lock == owner ]]; then
            actions=$(jq -c --argjson f "$feature" --argjson e "$kearly" '. + [{action: "fetch_threads", feature: $f, early: $e}]' <<<"$actions")
          fi
        fi
      else
        synth=$(jq -nc --argjson r "$(jq -c '.resources' <<<"$kc")" '{state: "none", resources: $r}')
        contested=$(jq -c --arg w "$(check_key_of "$kwith")" '[.[] | select(((.early | "\(.project_id)-\(.iid)") == $w) or ((.late | "\(.project_id)-\(.iid)") == $w))] | (.[0].resources // [])' <<<"$pairs")
        if protocol_may_close "$synth" "$contested" '[]' '[]' "$(jq -nc --argjson c "$complete" --arg s "$started" '{complete: $c, started_at: $s}')" "$kfound_at"; then
          closable=true
        fi
      fi
      if [[ $closable == true ]]; then
        if [[ $lock == owner ]]; then
          actions=$(jq -c --argjson f "$feature" --arg c "$kcid" --argjson t "$kthread" --argjson e "$kearly" --argjson l "$klate" \
            '. + [{action: "close", feature: $f, conflict_id: $c, thread: $t, early: $e, late: $l}]' <<<"$actions")
        fi
        continue
      fi
      conflicts=$(jq -c --argjson k "$kc" --argjson wr "$kwith_rec" --arg ts "$kstate" --arg pend "$kpending" --argjson e "$kearly" --argjson l "$klate" --argjson lm "$klm" '
        . + [{
          conflict_id: $k.conflict_id, with: $k.with, with_ref: ($k.with_ref // $wr.ref // null), with_branch: ($wr.branch // null), with_author: ($wr.author.name // null), with_mrs_merged: false,
          resources: $k.resources, entries: [], blocked_services: ($k.blocked_services // []), thread: $k.thread, thread_state: $ts, pending: $pend,
          found_at: $k.found_at, source: ($k.source // "known_file"), early: $e, late: $l, last_message: $lm}]' <<<"$conflicts")
    done < <(jq -c '.conflicts[]' <<<"$known")
    local checked version never services
    version=$(jq -c '{note_id, updated_at}' <<<"$record")
    checked=$(jq -c '.checked_intent' <<<"$known")
    never=$(jq -r '.last_success_check_at == null' <<<"$known")
    if [[ $own_scan == true && $complete == true ]]; then
      never=false
      checked=$version
    fi
    services=$(jq -c '[.entries[].service] + [.entries[].used_by // [] | .[]] | unique' <<<"$record")
    if [[ $lock == owner && $complete == true ]]; then
      actions=$(jq -c --argjson f "$feature" --argjson v "$version" '. + [{action: "record_check", feature: $f, intent_version: $v}]' <<<"$actions")
    fi
    out_features=$(jq -c --argjson f "$feature" --arg ref "$ref" --arg b "$branch" --argjson r "$repo_paths" --argjson sv "$services" --argjson v "$version" --argjson ch "$checked" \
      --argjson nv "$never" --arg lock "$lock" --argjson c "$conflicts" '. + [{
        feature: $f, ref: $ref, branch: $b, repos: $r, services: $sv, intent: "published", intent_version: $v, checked_intent: $ch, never_checked: $nv,
        lock: $lock, last_own_poll_at: null, last_thread_poll_at: null, mrs_merged: false, conflicts: $c}]' <<<"$out_features")
    out_repos=$(jq -c --argjson f "$feature" --argjson paths "$repo_paths" 'map(if (.path as $p | $paths | index($p)) then .feature = $f else . end)' <<<"$out_repos")
  done < <(jq -c '.[]' <<<"$groups")
  jq -nc --argjson f "$out_features" --argjson a "$actions" --argjson r "$out_repos" '{features: $f, actions: $a, repos: $r}'
}

check_offline_features() {
  local repos=$1 sid=$2 config=$3 repo features='[]' keys key known branch remote lock paths
  while IFS= read -r repo; do
    [[ -n $repo ]] || continue
    branch=$(jq -r '.branch' <<<"$repo")
    remote=$(jq -r '.remote_path // empty' <<<"$repo")
    [[ $(jq -r '.branch_iid != null and .in_scope != false' <<<"$repo") == true ]] || continue
    keys=
    [[ -n $remote ]] && keys=$(state_known_find "$remote" "$branch")
    if [[ -z $keys ]]; then
      features=$(jq -c --argjson r "$repo" '. + [{
        feature: null, ref: null, branch: $r.branch, repos: [$r.path], services: [($r.service // empty)], intent: "unknown", intent_version: null, checked_intent: null,
        never_checked: true, lock: "none", last_own_poll_at: null, last_thread_poll_at: null, mrs_merged: false, conflicts: []}]' <<<"$features")
      continue
    fi
    while IFS= read -r key; do
      [[ -n $key ]] || continue
      known=$(state_known_read "$key")
      lock=$(lock_status "$key" "$sid")
      paths=$(jq -nc --arg p "$(jq -r '.path' <<<"$repo")" '[$p]')
      features=$(jq -c --argjson k "$known" --argjson paths "$paths" --arg lock "$lock" '
        (map(select(.feature == $k.feature)) | length) as $have
        | if $have > 0 then map(if .feature == $k.feature then .repos += $paths | .repos |= unique else . end)
          else . + [{
            feature: $k.feature, ref: $k.ref, branch: $k.branch, repos: $paths, services: $k.services, intent: "published", intent_version: $k.checked_intent,
            checked_intent: $k.checked_intent, never_checked: ($k.last_success_check_at == null), lock: $lock, last_own_poll_at: null, last_thread_poll_at: null, mrs_merged: false,
            conflicts: ($k.conflicts | map({
              conflict_id, with, with_ref, with_branch: null, with_author: null, with_mrs_merged: false, resources, entries: [], blocked_services: (.blocked_services // []),
              thread: (.thread // null), thread_state: "unknown", pending: "wait", found_at, source: "known_file"}))}] end' <<<"$features")
    done <<<"$keys"
  done < <(jq -c '.[]' <<<"$repos")
  printf '%s\n' "$features"
}

check_connection_json() {
  local status=$1 scan=$2 started=$3 finished=$4
  jq -nc --arg st "$status" --argjson scan "$scan" --arg s "$started" --arg f "$finished" '{
    status: $st,
    last_quick_poll_ok_at: (if $scan != null and $scan.complete == true then $f else null end),
    last_full_scan_at: (if $scan != null and $scan.complete == true then $f else null end),
    last_full_scan_complete: ($scan != null and $scan.complete == true),
    last_full_scan_attempt_at: $s,
    scan_errors: (if $scan == null then [] else $scan.errors end),
    broken_intents: (if $scan == null then [] else $scan.broken end)}'
}

check_once() {
  local own=0 rc
  gitlab_cache_enter && own=1
  _check_once_run "$@"
  rc=$?
  if (( own )); then
    gitlab_cache_leave
  else
    gitlab_prefetch_wait
  fi
  return $rc
}

_check_once_run() {
  local sid=$1 repo_filter='' feature_filter='' cwd=$PWD config scope rc repos scan now
  shift
  while (( $# > 0 )); do
    case $1 in
      --fresh) shift ;;
      --repo) repo_filter=${2:-}; shift 2 || return 1 ;;
      --feature) feature_filter=${2:-}; shift 2 || return 1 ;;
      --cwd) cwd=${2:-}; shift 2 || return 1 ;;
      *) return 1 ;;
    esac
  done
  config=$(config_load "$sid") || return 2
  now=$(dx_now)
  local -x DX_REQUEST_TIMEOUT_S
  DX_REQUEST_TIMEOUT_S=$(jq -r '.request_timeout_s // 20' <<<"$config")
  local resolve_cwd=$cwd
  [[ -z $repo_filter ]] || resolve_cwd=$repo_filter
  local grp
  while IFS= read -r grp; do
    [[ -n $grp ]] || continue
    gitlab_prefetch gitlab_group_issues "$grp"
  done < <(jq -r '.scope.groups // [] | .[]' <<<"$config")
  local kdir thr
  kdir="$(dx_home)/features"
  if [[ -d $kdir ]] && compgen -G "$kdir/*.json" >/dev/null; then
    while IFS= read -r thr; do
      [[ -n $thr ]] || continue
      gitlab_prefetch gitlab_discussions "${thr% *}" "${thr#* }"
    done < <(jq -r '(.feature) as $f | [.conflicts[]? | ($f, .with) | "\(.project_id) \(.iid)"] | unique[]' "$kdir"/*.json 2>/dev/null | sort -u)
  fi
  gitlab_prefetch check_resolve_repos "$resolve_cwd" '{"projects":[],"sources":[]}' "$config"
  scope=$(scan_scope "$config" 2>/dev/null)
  rc=$?
  local result features connection status
  if (( rc == 2 )); then
    dx_log error "scope setup error: duplicate service names in the Scope"
    return 2
  fi
  if (( rc != 0 )); then
    repos=$(check_resolve_repos "$resolve_cwd" null "$config")
    [[ -z $repo_filter ]] || repos=$(jq -c --arg p "$(cd "$repo_filter" && pwd -P)" 'map(select(.path == $p))' <<<"$repos")
    features=$(check_offline_features "$repos" "$sid" "$config")
    status=offline
    (( rc == 12 )) && status=no_access
    connection=$(check_connection_json "$status" null "$now" "$now")
    jq -nc --arg sid "$sid" --arg now "$now" --argjson c "$connection" --argjson r "$repos" --argjson f "$features" --argjson cfg "$(check_hook_config "$config")" '{format: 1, session_id: $sid, written_at: $now, watcher_pid: null, paused: false, config: $cfg, connection: $c, notices: {unread: 0, last_event_at: null}, repos: $r, features: $f, actions: []}'
    return 0
  fi
  repos=$(check_resolve_repos "$resolve_cwd" "$scope" "$config")
  if [[ -n $repo_filter ]]; then
    repos=$(jq -c --arg p "$(cd "$repo_filter" && pwd -P)" 'map(select(.path == $p))' <<<"$repos")
  fi
  scan=$(scan_full "$config" "$scope")
  if [[ $(jq -r '.complete' <<<"$scan") == true ]]; then
    printf '%s\n' "$scope" | state_scope_write
  fi
  local cache input pass1 keys key known_map='{}' locks='{}' early_keys threads='{}' lockst
  cache=$(state_merge_intents '{}' "$scan")
  input=$(jq -nc --arg now "$now" --argjson c "$config" --arg sid "$sid" --argjson r "$repos" --argjson i "$cache" --argjson s "$scan"     '{now: $now, config: $c, session_id: $sid, repos: $r, intents: $i, scan: $s, threads: {}, late_notes: ($s.notify_notes), known: {}, locks: {}, own_scan: true}')
  pass1=$(check_evaluate "$input")
  while IFS= read -r key; do
    [[ -n $key ]] || continue
    known_map=$(jq -c --arg k "$key" --argjson d "$(state_known_read "$key")" '. + {($k): $d}' <<<"$known_map")
    lockst=$(lock_status "$key" "$sid")
    locks=$(jq -c --arg k "$key" --arg l "$lockst" '. + {($k): $l}' <<<"$locks")
  done < <(jq -r '.features[] | select(.feature != null) | "\(.feature.project_id)-\(.feature.iid)"' <<<"$pass1")
  early_keys=$(jq -nc --argjson p "$pass1" --argjson k "$known_map" '
    ([$p.features[].conflicts[] | .early | select(. != null)]
     + [$k | to_entries[] | .value.conflicts[] | select(.thread != null) | {project_id: .thread.project_id, iid: .thread.iid}])
    | unique_by([.project_id, .iid])')
  if [[ $(jq 'length' <<<"$early_keys") -gt 0 ]]; then
    threads=$(scan_pair_threads "$early_keys")
  fi
  input=$(jq -c --argjson k "$known_map" --argjson l "$locks" --argjson t "$threads" '.known = $k | .locks = $l | .threads = $t' <<<"$input")
  result=$(check_evaluate "$input")
  status=online
  if [[ $(jq -r '.no_access' <<<"$scan") == true ]]; then
    status=no_access
  elif [[ $(jq '[.errors[] | select(.error == 10 or .error == 11)] | length' <<<"$scan") -gt 0 ]]; then
    status=offline
  fi
  connection=$(check_connection_json "$status" "$scan" "$(jq -r '.started_at' <<<"$scan")" "$(jq -r '.finished_at' <<<"$scan")")
  jq -c --arg sid "$sid" --arg now "$now" --argjson c "$connection" --arg ff "$feature_filter" --argjson cfg "$(check_hook_config "$config")" '
    {format: 1, session_id: $sid, written_at: $now, watcher_pid: null, paused: false, config: $cfg, connection: $c, notices: {unread: 0, last_event_at: null},
     repos: .repos, features: ((if $ff == "" then .features else [.features[] | select(.ref == $ff)] end) | map(if .feature != null then .last_own_poll_at = $c.last_quick_poll_ok_at else . end)),
     actions: (if $ff == "" then .actions else (.features | map(select(.ref == $ff) | .feature)) as $fs | [.actions[] | select(.feature as $f | $fs | index($f) != null)] end)}' <<<"$result"
}
