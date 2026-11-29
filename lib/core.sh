dx_home() {
  local home=${DECROSSING_HOME:-$HOME/.decrossing}
  mkdir -p "$home"/config "$home"/sessions "$home"/run "$home"/state "$home"/features "$home"/events "$home"/log || return 7
  printf '%s\n' "$home"
}

dx_log() {
  local level=$1 message=$2 line
  line="$(dx_now) $level $message"
  printf '%s\n' "$line" >&2
  if [[ -n ${DX_LOG_FILE:-} ]]; then
    printf '%s\n' "$line" >> "$DX_LOG_FILE"
  fi
}

dx_now() {
  if [[ -n ${DECROSSING_NOW:-} ]]; then
    printf '%s\n' "$DECROSSING_NOW"
    return 0
  fi
  local frac=000
  if [[ -n ${EPOCHREALTIME:-} ]]; then
    frac=${EPOCHREALTIME#*.}
  fi
  TZ=UTC printf '%(%Y-%m-%dT%H:%M:%S)T.%sZ\n' -1 "${frac:0:3}"
}

dx_time_norm() {
  local re='^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\.([0-9]+))?Z$'
  [[ $1 =~ $re ]] || return 2
  local frac="${BASH_REMATCH[3]}000"
  printf '%s.%sZ\n' "${BASH_REMATCH[1]}" "${frac:0:3}"
}

dx_epoch() {
  local t
  t=$(dx_time_norm "$1") || return 2
  jq -n --arg t "${t%.*}Z" '$t | fromdateiso8601'
}

dx_age_s() {
  local now before
  now=$(dx_epoch "$(dx_now)") || return 2
  before=$(dx_epoch "$1") || return 2
  printf '%s\n' "$((now - before))"
}

dx_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d ' ' -f 1
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d ' ' -f 1
  else
    dx_log error "missing tool: shasum or sha256sum"
    return 7
  fi
}

dx_atomic_write() {
  local path=$1 tmp="$1.tmp.$$"
  if cat > "$tmp" && mv -f "$tmp" "$path"; then
    return 0
  fi
  rm -f "$tmp"
  return 7
}

dx_tree_pids() {
  local child
  printf '%s\n' "$1"
  while read -r child; do
    dx_tree_pids "$child"
  done < <(pgrep -P "$1" 2>/dev/null)
}

dx_timeout() {
  local limit=$1 pid start i step=0
  local -a steps=(0.01 0.02 0.04 0.08 0.1) tree
  shift
  "$@" <&0 &
  pid=$!
  start=$SECONDS
  while dx_pid_alive "$pid"; do
    if (( SECONDS - start >= limit )); then
      mapfile -t tree < <(dx_tree_pids "$pid")
      kill -TERM "${tree[@]}" 2>/dev/null
      for (( i = 0; i < 10; i++ )); do
        dx_pid_alive "$pid" || break
        sleep 0.1
      done
      kill -KILL "${tree[@]}" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep "${steps[step]}"
    if (( step < ${#steps[@]} - 1 )); then
      step=$(( step + 1 ))
    fi
  done
  wait "$pid"
}

dx_regex_group1() {
  local out
  out=$(jq -rn --arg t "$2" --arg r "$1" '[$t | match($r)] | if length == 0 or .[0].captures[0].string == null then empty else .[0].captures[0].string end') || return 2
  [[ -n $out ]] || return 1
  printf '%s\n' "$out"
}

dx_regex_test() {
  jq -en --arg t "$2" --arg r "$1" '$t | test($r)' >/dev/null
}

dx_pid_alive() {
  kill -0 "$1" 2>/dev/null
}

dx_feature_key() {
  local out
  out=$(jq -er 'if (.project_id | type) == "number" and (.iid | type) == "number" then "\(.project_id)-\(.iid)" else error("feature") end' <<<"$1" 2>/dev/null) || return 2
  printf '%s\n' "$out"
}

dx_ref_split() {
  local re='^(.+)#([1-9][0-9]*)$'
  [[ $1 =~ $re ]] || return 2
  jq -nc --arg s "${BASH_REMATCH[1]}" --argjson i "${BASH_REMATCH[2]}" '{service: $s, iid: $i}'
}

dx_session_id() {
  local id=${1:-${DECROSSING_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-}}}
  [[ -n $id ]] || return 4
  printf '%s\n' "$id"
}

dx_require_tools() {
  local tool
  if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
    dx_log error "bash 4.4 or newer required, found $BASH_VERSION"
    return 7
  fi
  local -a tools=("$@")
  if (( $# == 0 )); then
    tools=(jq yq "${DECROSSING_GLAB:-glab}" git)
  fi
  for tool in "${tools[@]}"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      dx_log error "missing tool: $tool"
      return 7
    fi
  done
  if (( $# == 0 )) && ! command -v shasum >/dev/null 2>&1 && ! command -v sha256sum >/dev/null 2>&1; then
    dx_log error "missing tool: shasum or sha256sum"
    return 7
  fi
  return 0
}

dx_glab() {
  local bin=${DECROSSING_GLAB:-glab}
  if [[ -n ${DECROSSING_GITLAB_HOST:-} ]]; then
    "$bin" "$@" --hostname "$DECROSSING_GITLAB_HOST"
  else
    "$bin" "$@"
  fi
}
