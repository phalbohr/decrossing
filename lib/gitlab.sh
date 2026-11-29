gitlab_urlencode() {
  jq -rn --arg v "$1" '$v | @uri'
}

gitlab_project_ref() {
  if [[ $1 =~ ^[0-9]+$ ]]; then
    printf '%s\n' "$1"
  else
    gitlab_urlencode "$1"
  fi
}

gitlab_error_class() {
  local rc=$1 text=${2:-} code
  local http_re='HTTP[ ]([0-9]{3})'
  local net_re='dial tcp|no such host|connection refused|connection reset|i/o timeout|network is unreachable|TLS handshake|x509|context deadline|unexpected EOF|lookup '
  if (( rc == 124 )); then
    printf '10\n'
    return 0
  fi
  if [[ $text =~ $http_re ]]; then
    code=${BASH_REMATCH[1]}
    case $code in
      401) printf '11\n' ;;
      403|404) printf '12\n' ;;
      429) printf '13\n' ;;
      5??) printf '14\n' ;;
      *) printf '15\n' ;;
    esac
    return 0
  fi
  if [[ $text =~ $net_re ]]; then
    printf '10\n'
    return 0
  fi
  printf '15\n'
}

gitlab_run() {
  local out err rc class
  out=$(mktemp "${TMPDIR:-/tmp}/dx-gl-out.XXXXXX") || return 15
  err=$(mktemp "${TMPDIR:-/tmp}/dx-gl-err.XXXXXX") || { rm -f "$out"; return 15; }
  dx_timeout "${DX_REQUEST_TIMEOUT_S:-20}" dx_glab api "$@" >"$out" 2>"$err"
  rc=$?
  if (( rc == 0 )); then
    cat "$out"
    rm -f "$out" "$err"
    return 0
  fi
  class=$(gitlab_error_class "$rc" "$(cat "$err")")
  dx_log warn "glab api $1 failed (class $class): $(head -c 200 "$err" | tr '\n' ' ')"
  rm -f "$out" "$err"
  return "$class"
}

gitlab_cache_enter() {
  [[ -z ${DX_REQ_CACHE:-} ]] || return 1
  DX_REQ_CACHE=$(mktemp -d "${TMPDIR:-/tmp}/dx-req.XXXXXX") || { unset DX_REQ_CACHE; return 1; }
  DX_REQ_CACHE_STARTED=$(dx_now)
  export DX_REQ_CACHE DX_REQ_CACHE_STARTED
  DX_PREFETCH_PIDS=()
  : > "$DX_REQ_CACHE/gen"
}

gitlab_prefetch_wait() {
  if (( ${#DX_PREFETCH_PIDS[@]} > 0 )); then
    wait "${DX_PREFETCH_PIDS[@]}" 2>/dev/null
  fi
  DX_PREFETCH_PIDS=()
}

gitlab_cache_leave() {
  [[ -n ${DX_REQ_CACHE:-} ]] || return 0
  gitlab_prefetch_wait
  rm -rf "$DX_REQ_CACHE"
  unset DX_REQ_CACHE DX_REQ_CACHE_STARTED
}

gitlab_prefetch() {
  [[ -n ${DX_REQ_CACHE:-} ]] || return 0
  ( "$@" >/dev/null 2>&1 ) &
  DX_PREFETCH_PIDS+=($!)
}

gitlab_cache_file() {
  local h
  h=$(printf '%s' "$1" | cksum)
  printf '%s/%s-%s\n' "$DX_REQ_CACHE" "${h%% *}" "${#1}"
}

gitlab_cache_gen() {
  local g
  g=$(<"$DX_REQ_CACHE/gen")
  printf '%s\n' "${#g}"
}

gitlab_cache_invalidate() {
  local path=$1 f key re_issue='^projects/([0-9]+)/issues/([0-9]+)' scope=
  printf x >> "$DX_REQ_CACHE/gen" 2>/dev/null
  if [[ $path =~ $re_issue ]]; then
    scope="projects/${BASH_REMATCH[1]}/issues/${BASH_REMATCH[2]}"
  fi
  for f in "$DX_REQ_CACHE"/*.key; do
    [[ -f $f ]] || continue
    key=$(<"$f")
    if [[ -n $scope ]]; then
      if [[ $key == "$scope"* && ( ${key:${#scope}:1} != [0-9] ) ]] || [[ $key == groups/*/issues* || $key == projects/*/issues\?* ]]; then
        rm -f "${f%.key}.out" "$f"
      fi
    elif [[ $key == */issues* || $key == */discussions* || $key == */notes* ]]; then
      rm -f "${f%.key}.out" "$f"
    fi
  done
}

gitlab_cached_get() {
  local path=$1 f gen i waited=0 tmp rc
  f=$(gitlab_cache_file "$path")
  while :; do
    if [[ -f $f.out && $(<"$f.key") == "$path" ]] && cat "$f.out" 2>/dev/null; then
      return 0
    fi
    if mkdir "$f.lock" 2>/dev/null; then
      break
    fi
    for (( i = 0; i < 400; i++ )); do
      [[ -f $f.out || ! -d $f.lock ]] && break
      sleep 0.05
    done
    if [[ -f $f.out ]]; then
      continue
    fi
    if [[ -d $f.lock ]]; then
      gitlab_run -X GET "$path"
      return $?
    fi
    (( waited++ < 3 )) || { gitlab_run -X GET "$path"; return $?; }
  done
  gen=$(gitlab_cache_gen)
  tmp=$f.tmp.$$.$BASHPID
  gitlab_run -X GET "$path" > "$tmp"
  rc=$?
  if (( rc == 0 )); then
    cat "$tmp"
    if [[ $(gitlab_cache_gen) == "$gen" ]]; then
      printf '%s' "$path" > "$f.key"
      mv -f "$tmp" "$f.out"
    fi
  fi
  rm -f "$tmp"
  rmdir "$f.lock" 2>/dev/null
  return $rc
}

gitlab_api() {
  local method=$1 path=$2 input=${3:-} rc
  if [[ -n ${DX_REQ_CACHE:-} && -d $DX_REQ_CACHE ]]; then
    if [[ $method == GET && -z $input && -z ${DX_NO_CACHE:-} ]]; then
      gitlab_cached_get "$path"
      return $?
    fi
    if [[ $method != GET ]]; then
      printf x >> "$DX_REQ_CACHE/gen" 2>/dev/null
    fi
  fi
  if [[ -n $input ]]; then
    gitlab_run -X "$method" "$path" --input "$input" -H 'Content-Type: application/json'
  else
    gitlab_run -X "$method" "$path"
  fi
  rc=$?
  if [[ $method != GET && -n ${DX_REQ_CACHE:-} && -d $DX_REQ_CACHE ]]; then
    gitlab_cache_invalidate "$path"
  fi
  return $rc
}

gitlab_get_all() {
  local path=$1 sep='?' page=1 tmp body count rc
  [[ $path == *\?* ]] && sep='&'
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/dx-gl-pages.XXXXXX") || return 15
  while (( page <= 2000 )); do
    body=$(gitlab_api GET "${path}${sep}per_page=100&page=${page}")
    rc=$?
    if (( rc != 0 )); then
      rm -rf "$tmp"
      return "$rc"
    fi
    if ! count=$(jq -e 'if type == "array" then length else error("not an array") end' <<<"$body" 2>/dev/null); then
      rm -rf "$tmp"
      dx_log warn "unexpected response for $path: not a JSON array"
      return 15
    fi
    printf '%s\n' "$body" > "$tmp/$(printf '%05d' "$page").json"
    (( count < 100 )) && break
    page=$((page + 1))
  done
  jq -cs 'add // []' "$tmp"/*.json
  rc=$?
  rm -rf "$tmp"
  return $rc
}

gitlab_current_user() {
  local body
  body=$(gitlab_api GET user) || return $?
  jq -c '{id, username, name}' <<<"$body"
}

gitlab_project() {
  gitlab_api GET "projects/$(gitlab_project_ref "$1")"
}

gitlab_group_projects() {
  gitlab_get_all "groups/$(gitlab_urlencode "$1")/projects?include_subgroups=true&with_shared=false&archived=false"
}

gitlab_issue() {
  gitlab_api GET "projects/$1/issues/$2"
}

gitlab_group_issues() {
  gitlab_get_all "groups/$(gitlab_urlencode "$1")/issues?state=opened"
}

gitlab_project_issues() {
  gitlab_get_all "projects/$1/issues?state=opened"
}

gitlab_notes() {
  gitlab_get_all "projects/$1/issues/$2/notes?sort=asc&order_by=created_at"
}

gitlab_notes_since() {
  local pid=$1 iid=$2 cursor=$3 page=1 body count rc older
  local acc='[]'
  cursor=$(dx_time_norm "$cursor") || return 15
  while (( page <= 2000 )); do
    body=$(gitlab_api GET "projects/$pid/issues/$iid/notes?sort=desc&order_by=updated_at&per_page=100&page=$page")
    rc=$?
    (( rc == 0 )) || return "$rc"
    count=$(jq -e 'if type == "array" then length else error("not an array") end' <<<"$body" 2>/dev/null) || return 15
    older=$(jq -r --arg c "$cursor" '[.[] | select(.updated_at < $c)] | length' <<<"$body") || return 15
    acc=$(jq -c --arg c "$cursor" --argjson page "$body" '. + [$page[] | select(.updated_at >= $c)]' <<<"$acc") || return 15
    (( older > 0 || count < 100 )) && break
    page=$((page + 1))
  done
  printf '%s\n' "$acc"
}

gitlab_discussions() {
  gitlab_get_all "projects/$1/issues/$2/discussions"
}

gitlab_discussion() {
  gitlab_api GET "projects/$1/issues/$2/discussions/$3"
}

gitlab_body_input() {
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/dx-gl-body.XXXXXX") || return 15
  jq -Rs '{body: .}' "$1" > "$tmp" || { rm -f "$tmp"; return 15; }
  printf '%s\n' "$tmp"
}

gitlab_write() {
  local method=$1 path=$2 bodyfile=$3 input rc
  input=$(gitlab_body_input "$bodyfile") || return 15
  gitlab_api "$method" "$path" "$input"
  rc=$?
  rm -f "$input"
  return $rc
}

gitlab_note_create() {
  gitlab_write POST "projects/$1/issues/$2/notes" "$3"
}

gitlab_note_update() {
  gitlab_write PUT "projects/$1/issues/$2/notes/$3" "$4"
}

gitlab_discussion_create() {
  gitlab_write POST "projects/$1/issues/$2/discussions" "$3"
}

gitlab_discussion_note_create() {
  gitlab_write POST "projects/$1/issues/$2/discussions/$3/notes" "$4"
}

gitlab_branch_mrs() {
  gitlab_get_all "projects/$1/merge_requests?source_branch=$(gitlab_urlencode "$2")&state=all"
}

gitlab_notes_last_edited() {
  local -a ids=("$@")
  local acc='{}' start=0 chunk query id body rc
  (( ${#ids[@]} > 0 )) || { printf '{}\n'; return 0; }
  while (( start < ${#ids[@]} )); do
    chunk=("${ids[@]:start:50}")
    query='query {'
    for id in "${chunk[@]}"; do
      [[ $id =~ ^[0-9]+$ ]] || return 15
      query+=" n${id}: note(id: \"gid://gitlab/Note/${id}\") { lastEditedBy { username } }"
    done
    query+=' }'
    body=$(gitlab_run graphql -f "query=$query")
    rc=$?
    (( rc == 0 )) || return "$rc"
    acc=$(jq -c --argjson acc "$acc" '
      if (.data | type) != "object" then error("no data")
      else $acc + ([.data | to_entries[] | select(.value != null) | {key: (.key | ltrimstr("n")), value: {last_edited_by: (.value.lastEditedBy | if . == null then null else (.username // "") end)}}] | from_entries)
      end' <<<"$body" 2>/dev/null) || return 15
    start=$((start + 50))
  done
  printf '%s\n' "$acc"
}
