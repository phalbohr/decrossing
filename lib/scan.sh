scan_remote_path() {
  local url=$1 re_url='^[a-zA-Z][a-zA-Z0-9+.-]*://([^@/]+@)?[^/]+/(.+)$' re_scp='^[^@/]+@[^:/]+:(.+)$' out=
  if [[ $url =~ $re_url ]]; then
    out=${BASH_REMATCH[2]}
  elif [[ $url =~ $re_scp ]]; then
    out=${BASH_REMATCH[1]}
  else
    return 1
  fi
  out=${out%/}
  out=${out%.git}
  printf '%s\n' "$out"
}

scan_scope() {
  local config=$1 group path list proj rc dup
  local projects='[]' sources='[]' exclude
  exclude=$(jq -c '.scope.exclude // []' <<<"$config") || return 2
  while IFS= read -r group; do
    [[ -n $group ]] || continue
    list=$(gitlab_group_projects "$group")
    rc=$?
    (( rc == 0 )) || return "$rc"
    projects=$(jq -c --argjson list "$list" --argjson ex "$exclude" \
      '. + [$list[] | select(.path_with_namespace as $p | $ex | index($p) | not) | {id, name, path: .path_with_namespace, }]' <<<"$projects") || return 2
    sources=$(jq -c --arg p "$group" '. + [{kind: "group", path: $p, id: null}]' <<<"$sources")
  done < <(jq -r '.scope.groups // [] | .[]' <<<"$config")
  while IFS= read -r path; do
    [[ -n $path ]] || continue
    proj=$(gitlab_project "$path")
    rc=$?
    (( rc == 0 )) || return "$rc"
    projects=$(jq -c --argjson p "$proj" '. + [{id: $p.id, name: $p.name, path: $p.path_with_namespace}]' <<<"$projects") || return 2
    sources=$(jq -c --arg p "$path" --argjson id "$(jq -c '.id' <<<"$proj")" '. + [{kind: "project", path: $p, id: $id}]' <<<"$sources")
  done < <(jq -r '.scope.projects // [] | .[]' <<<"$config")
  projects=$(jq -c 'unique_by(.id)' <<<"$projects")
  dup=$(jq -r '[group_by(.name)[] | select(length > 1) | .[0].name] | join(", ")' <<<"$projects")
  if [[ -n $dup ]]; then
    dx_log error "duplicate service names in scope: $dup"
    return 2
  fi
  jq -nc --argjson p "$projects" --argjson s "$sources" '{projects: $p, sources: $s}'
}

scan_repo_project() {
  local repo=$1 scope=${2:-null} snapshot=${3:-null} remote rpath proj rc out
  [[ -n $scope ]] || scope=null
  [[ -n $snapshot ]] || snapshot=null
  remote=$(git -C "$repo" remote get-url origin 2>/dev/null) || remote=
  rpath=$(scan_remote_path "$remote") || rpath=
  if [[ -z $rpath ]]; then
    printf '{"project_id":null,"service":null,"in_scope":null}\n'
    return 0
  fi
  if [[ $scope != null ]]; then
    if proj=$(gitlab_project "$rpath" 2>/dev/null); then
      jq -nc --argjson p "$proj" --argjson s "$scope" \
        '{project_id: $p.id, service: $p.name, in_scope: ([$s.projects[] | select(.id == $p.id)] | length > 0)}'
      return 0
    fi
  fi
  out=$(jq -c --arg p "$rpath" '
    if . == null then {project_id: null, service: null, in_scope: null}
    else ([.projects[] | select(.path == $p)] | .[0]) as $m
      | if $m == null then {project_id: null, service: null, in_scope: null}
        else {project_id: $m.id, service: $m.name, in_scope: true} end
    end' <<<"$snapshot")
  rc=$?
  if (( rc != 0 )); then
    out='{"project_id":null,"service":null,"in_scope":null}'
  fi
  printf '%s\n' "$out"
}

scan_issue_intents() {
  local feature=$1 service=$2 issue=$3 notes=$4 config=$5
  local max pid ref confidential note body parsed doc record reason errtext nid author
  local records='[]' errors='[]'
  max=$(jq -r '.intent_max_bytes // 65536' <<<"$config")
  pid=$(jq -r '.project_id' <<<"$feature")
  ref="$service#$(jq -r '.iid' <<<"$feature")"
  confidential=$(jq -r '.confidential // false' <<<"$issue")
  while IFS= read -r note; do
    [[ -n $note ]] || continue
    body=$(jq -r '.body' <<<"$note")
    nid=$(jq -r '.id' <<<"$note")
    author=$(jq -r '.author.name // .author.username // ""' <<<"$note")
    reason=
    parsed=$(printf '%s' "$body" | codec_note_parse "$max")
    if [[ $(jq -r '.ok' <<<"$parsed") == true && $(jq -r '.marker' <<<"$parsed") == intent ]]; then
      doc=$(jq -c '.doc' <<<"$parsed")
      if [[ $confidential == true ]]; then
        reason=confidential
      elif errtext=$(intent_validate "$doc" "$config" 2>&1 >/dev/null); then
        if record=$(intent_record "$feature" "$ref" "$note" "$doc" "$config" 2>/dev/null); then
          records=$(jq -c --argjson r "$record" --argjson i "$issue" '. + [$r | .issue_state = ($i.state // .issue_state)]' <<<"$records")
        else
          reason=invalid_schema
        fi
      elif [[ $errtext == *unknown_schema* ]]; then
        reason=unknown_schema
      else
        reason=invalid_schema
      fi
    elif [[ $confidential == true ]]; then
      reason=confidential
    else
      case $(jq -r '.error // ""' <<<"$parsed") in
        too_large) reason=too_large ;;
        invalid_yaml) reason=invalid_yaml ;;
        *) reason=invalid_schema ;;
      esac
    fi
    if [[ -n $reason ]]; then
      errors=$(jq -c --arg r "$reason" --argjson id "$nid" --arg a "$author" '. + [{reason: $r, note_ids: [$id], authors: [$a]}]' <<<"$errors")
    fi
  done < <(jq -c '.[] | select(.system != true) | select((.body // "") | split("\n")[0] | test("^<!-- intent( [^>]*)? -->$"))' <<<"$notes")
  if [[ $confidential == true ]]; then
    errors=$(jq -c '[{reason: "confidential", note_ids: (map(.note_ids[0])), authors: (map(.authors[0]) | unique)}] | if .[0].note_ids == [] then [] else . end' <<<"$errors")
    records='[]'
  fi
  errors=$(jq -c --argjson r "$records" '
    ([$r[] | select(.status == "active")]) as $act
    | if ($act | length) > 1 then . + [{reason: "two_active", note_ids: ($act | map(.note_id)), authors: ($act | map(.author.name // .author.username) | unique)}] else . end' <<<"$errors")
  jq -nc --argjson r "$records" --argjson e "$errors" '{records: $r, errors: $e}'
}

scan_wait_slot() {
  local max=$1 pid
  local -a alive
  while (( ${#SCAN_PIDS[@]} >= max )); do
    wait -n 2>/dev/null
    alive=()
    for pid in "${SCAN_PIDS[@]}"; do
      if kill -0 "$pid" 2>/dev/null; then
        alive+=("$pid")
      fi
    done
    SCAN_PIDS=("${alive[@]}")
  done
}

scan_source_job() {
  local tmp=$1 idx=$2 kind=$3 spath=$4 sid=$5 body rc
  if [[ $kind == group ]]; then
    body=$(gitlab_group_issues "$spath")
  else
    body=$(gitlab_project_issues "$sid")
  fi
  rc=$?
  if (( rc == 0 )); then
    printf '%s\n' "$body" > "$tmp/src-$idx.json"
  else
    jq -nc --arg s "$kind:$spath" --argjson e "$rc" '{source: $s, request: "issues", error: $e}' > "$tmp/src-$idx.err"
  fi
}

scan_issue_job() {
  local tmp=$1 issue=$2 config=$3 projects=$4
  local pid iid key service ref notes rc feature intents notify
  pid=$(jq -r '.project_id' <<<"$issue")
  iid=$(jq -r '.iid' <<<"$issue")
  key="$pid-$iid"
  service=$(jq -r --argjson p "$pid" '[.[] | select(.id == $p)][0].name' <<<"$projects")
  ref="$service#$iid"
  notes=$(gitlab_notes "$pid" "$iid")
  rc=$?
  if (( rc != 0 )); then
    jq -nc --arg s "issue:$ref" --arg r "projects/$pid/issues/$iid/notes" --argjson e "$rc" '{source: $s, request: $r, error: $e}' > "$tmp/issue-$key.err"
    return 0
  fi
  feature=$(jq -nc --argjson p "$pid" --argjson i "$iid" '{project_id: $p, iid: $i}')
  intents=$(scan_issue_intents "$feature" "$service" "$issue" "$notes" "$config")
  notify=$(jq -c '[.[] | select(.system != true) | select((.body // "") | split("\n")[0] == "<!-- decross:notify -->")]' <<<"$notes")
  jq -nc --arg key "$key" --arg ref "$ref" --argjson issue "$issue" --argjson intents "$intents" --argjson notify "$notify" \
    '{key: $key, ref: $ref, issue: {state: $issue.state, confidential: ($issue.confidential // false), title: $issue.title}, intents: $intents, notify: $notify}' \
    > "$tmp/issue-$key.json"
}

scan_full() {
  local config=$1 scope=$2
  local -x DX_REQUEST_TIMEOUT_S
  local parallel tmp started finished idx ids issues issue
  local SCAN_PIDS=()
  DX_REQUEST_TIMEOUT_S=$(jq -r '.request_timeout_s // 20' <<<"$config")
  parallel=$(jq -r '.full_scan_parallel // 16' <<<"$config")
  started=${DX_REQ_CACHE_STARTED:-}
  [[ -n $started && -n ${DX_REQ_CACHE:-} ]] || started=$(dx_now)
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dx-scan.XXXXXX") || return 15
  idx=0
  local kind spath sid
  while IFS=$'\t' read -r kind spath sid; do
    [[ -n $kind ]] || continue
    scan_wait_slot "$parallel"
    scan_source_job "$tmp" "$idx" "$kind" "$spath" "$sid" &
    SCAN_PIDS+=($!)
    idx=$((idx + 1))
  done < <(jq -r '.sources[] | [.kind, .path, (.id // "")] | @tsv' <<<"$scope")
  wait 2>/dev/null
  SCAN_PIDS=()
  ids=$(jq -c '[.projects[].id]' <<<"$scope")
  issues='[]'
  if compgen -G "$tmp/src-*.json" >/dev/null; then
    issues=$(jq -cs --argjson ids "$ids" '[.[][] | select(.project_id as $p | $ids | index($p))] | unique_by([.project_id, .iid])' "$tmp"/src-*.json)
  fi
  local projects
  projects=$(jq -c '.projects' <<<"$scope")
  while IFS= read -r issue; do
    [[ -n $issue ]] || continue
    scan_wait_slot "$parallel"
    scan_issue_job "$tmp" "$issue" "$config" "$projects" &
    SCAN_PIDS+=($!)
  done < <(jq -c '.[]' <<<"$issues")
  wait 2>/dev/null
  SCAN_PIDS=()
  finished=$(dx_now)
  local -a errfiles=() issuefiles=()
  compgen -G "$tmp/src-*.err" >/dev/null && errfiles+=("$tmp"/src-*.err)
  compgen -G "$tmp/issue-*.err" >/dev/null && errfiles+=("$tmp"/issue-*.err)
  compgen -G "$tmp/issue-*.json" >/dev/null && issuefiles+=("$tmp"/issue-*.json)
  local errors='[]' results='[]'
  if (( ${#errfiles[@]} > 0 )); then
    errors=$(jq -cs '.' "${errfiles[@]}")
  fi
  if (( ${#issuefiles[@]} > 0 )); then
    results=$(jq -cs '.' "${issuefiles[@]}")
  fi
  rm -rf "$tmp"
  jq -nc --arg s "$started" --arg f "$finished" --argjson errors "$errors" --argjson results "$results" '
    ($results | map(select(.intents.errors | length > 0) | . as $r | .intents.errors[] | {ref: $r.ref, note_ids, authors, reason})) as $broken
    | {
        started_at: $s,
        finished_at: $f,
        complete: (($errors | length) == 0 and ($broken | length) == 0),
        errors: ($errors | sort_by(.source, .request)),
        no_access: ([$errors[] | select(.error == 12 and (.source | startswith("issue:") | not))] | length > 0),
        broken: ($broken | sort_by(.ref, .reason)),
        issues: ($results | map({key: .key, value: .issue}) | from_entries),
        intents: ([$results[].intents.records[]] | sort_by(.feature.project_id, .feature.iid, .note_id)),
        notify_notes: ($results | map({key: .key, value: .notify}) | from_entries)
      }'
}

scan_overlap_cursor() {
  local updated=$1 overlap=$2
  jq -rn --arg t "${updated%.*}Z" --argjson o "$overlap" '($t | fromdateiso8601) - $o | strftime("%Y-%m-%dT%H:%M:%S.000Z")'
}

scan_quick() {
  local feature=$1 cursor=${2:-null} pid iid overlap notes rc since
  [[ -n $cursor ]] || cursor=null
  pid=$(jq -r '.project_id' <<<"$feature")
  iid=$(jq -r '.iid' <<<"$feature")
  overlap=${DX_QUICK_POLL_OVERLAP_S:-120}
  if [[ $cursor == null ]]; then
    notes=$(gitlab_notes "$pid" "$iid")
  else
    since=$(scan_overlap_cursor "$(jq -r '.updated_at' <<<"$cursor")" "$overlap") || {
      printf '{"ok":false,"error":15}\n'
      return 0
    }
    notes=$(gitlab_notes_since "$pid" "$iid" "$since")
  fi
  rc=$?
  if (( rc != 0 )); then
    jq -nc --argjson e "$rc" '{ok: false, error: $e}'
    return 0
  fi
  jq -nc --argjson n "$notes" --argjson c "$cursor" '
    ($n | map({updated_at, id}) | sort_by(.updated_at, .id) | last) as $last
    | {ok: true, notes: $n, cursor: (if $last == null then $c elif $c == null then $last elif ($last.updated_at > $c.updated_at or ($last.updated_at == $c.updated_at and $last.id > $c.id)) then $last else $c end)}'
}

scan_annotate_edits() {
  local discussions=$1 cache=${2:-'{}'} ids id edited rc
  [[ -n $cache ]] || cache='{}'
  ids=$(jq -r --argjson c "$cache" '
    [.[].notes[]
      | select((.body // "") | split("\n")[0] | test("^<!-- decross:"))
      | ((.id | tostring) + "|" + .updated_at) as $k
      | select($c | has($k) | not)
      | .id] | .[]' <<<"$discussions") || return 15
  local -a list=()
  while IFS= read -r id; do
    [[ -n $id ]] && list+=("$id")
  done <<<"$ids"
  edited='{}'
  if (( ${#list[@]} > 0 )); then
    edited=$(gitlab_notes_last_edited "${list[@]}")
    rc=$?
    (( rc == 0 )) || return "$rc"
  fi
  jq -c --argjson c "$cache" --argjson e "$edited" '
    map(.notes |= map(
      if ((.body // "") | split("\n")[0] | test("^<!-- decross:")) then
        ((.id | tostring) + "|" + .updated_at) as $k
        | (.id | tostring) as $i
        | if ($c | has($k)) then .last_edited_by = $c[$k].last_edited_by
          elif ($e | has($i)) then .last_edited_by = $e[$i].last_edited_by
          else empty end
      else . end))' <<<"$discussions"
}

scan_threads() {
  local feature=$1 cache=${2:-'{}'} discussions rc
  discussions=$(gitlab_discussions "$(jq -r '.project_id' <<<"$feature")" "$(jq -r '.iid' <<<"$feature")")
  rc=$?
  (( rc == 0 )) || return "$rc"
  scan_annotate_edits "$discussions" "$cache"
}

scan_thread() {
  local feature=$1 did=$2 cache=${3:-'{}'} discussion rc out
  discussion=$(gitlab_discussion "$(jq -r '.project_id' <<<"$feature")" "$(jq -r '.iid' <<<"$feature")" "$did")
  rc=$?
  (( rc == 0 )) || return "$rc"
  out=$(scan_annotate_edits "[$discussion]" "$cache") || return $?
  jq -c '.[0]' <<<"$out"
}

scan_pair_job() {
  local tmp=$1 feature=$2 cache=$3 key out rc
  key=$(dx_feature_key "$feature")
  out=$(scan_threads "$feature" "$cache")
  rc=$?
  if (( rc == 0 )); then
    jq -nc --arg k "$key" --argjson v "$out" '{($k): $v}' > "$tmp/$key.json"
  else
    jq -nc --arg k "$key" --argjson e "$rc" '{($k): {error: $e}}' > "$tmp/$key.json"
  fi
}

scan_pair_threads() {
  local features=$1 cache=${2:-'{}'} tmp feature parallel
  local SCAN_PIDS=()
  [[ -n $cache ]] || cache='{}'
  parallel=${DX_FULL_SCAN_PARALLEL:-8}
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dx-pair.XXXXXX") || return 15
  while IFS= read -r feature; do
    [[ -n $feature ]] || continue
    scan_wait_slot "$parallel"
    scan_pair_job "$tmp" "$feature" "$cache" &
    SCAN_PIDS+=($!)
  done < <(jq -c '.[]' <<<"$features")
  wait 2>/dev/null
  if compgen -G "$tmp/*.json" >/dev/null; then
    jq -cs 'add // {}' "$tmp"/*.json
  else
    printf '{}\n'
  fi
  rm -rf "$tmp"
}

scan_feature_mrs_merged() {
  local record=$1 scope=$2 branch service pid mrs rc any=false
  branch=$(jq -r '.branch' <<<"$record")
  while IFS= read -r service; do
    [[ -n $service ]] || continue
    pid=$(jq -r --arg s "$service" '[.projects[] | select(.name == $s)][0].id // empty' <<<"$scope")
    [[ -n $pid ]] || continue
    mrs=$(gitlab_branch_mrs "$pid" "$branch")
    rc=$?
    (( rc == 0 )) || return "$rc"
    if [[ $(jq 'length' <<<"$mrs") -gt 0 ]]; then
      any=true
      if [[ $(jq '[.[] | select(.state != "merged")] | length' <<<"$mrs") -gt 0 ]]; then
        printf 'false\n'
        return 0
      fi
    fi
  done < <(jq -r '[.entries[] | (select(.relation == "owns") | .service), ((.used_by // [])[])] | unique | .[]' <<<"$record")
  printf '%s\n' "$any"
}
