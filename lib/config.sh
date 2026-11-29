CONFIG_DEFAULTS='{"scope":{"groups":[],"projects":[],"exclude":[]},"block_mode":"service","push_check":true,"branch_pattern":"^(?:[\\w-]+/)?(\\d+)-","resource_types":["endpoints","tables","events","routes"],"owns_uses_conflict":true,"hook_mode":"deny","bash_allow":[],"max_counter_rounds":2,"message_max_bytes":16384,"intent_max_bytes":65536,"poll_own_issue_s":10,"poll_thread_s":5,"thread_slowdown_after_s":600,"thread_slowdown_interval_s":60,"full_scan_interval_s":300,"full_scan_parallel":16,"reminder_s":600,"other_side_timeout_s":1800,"state_max_age_s":30,"quick_poll_stale_s":60,"full_scan_stale_factor":2,"hook_fallback_min_interval_s":10,"request_timeout_s":20,"quick_poll_overlap_s":120,"auto_mode":false,"paused":false}'
CONFIG_SESSION_KEYS='["poll_own_issue_s","poll_thread_s","thread_slowdown_after_s","thread_slowdown_interval_s","full_scan_interval_s","full_scan_parallel","reminder_s","other_side_timeout_s","state_max_age_s","quick_poll_stale_s","full_scan_stale_factor","hook_fallback_min_interval_s","request_timeout_s","quick_poll_overlap_s","auto_mode","paused"]'
config_flat_def() {
  cat <<'JQ'
def flat(p): to_entries[] | (p + [.key]) as $q | if (.value | type) == "object" then (.value | flat($q)) else {path: $q, value: .value} end;
JQ
}

config_valid_def() {
  cat <<'JQ'
def enums: {"block_mode": ["service", "session"], "hook_mode": ["deny", "warn"]};
def known($e): (try ($d | getpath($e.path)) catch null) as $t
  | ($e.path | join(".")) as $k
  | ($t | type) as $tt
  | ($e.value | type) as $vt
  | if $tt == "number" then $vt == "number" and $e.value == ($e.value | floor) and $e.value >= 1
    elif $tt == "boolean" then $vt == "boolean"
    elif $tt == "array" then $vt == "array" and all($e.value[]; type == "string")
    elif $tt == "string" then $vt == "string" and ((enums[$k] // [$e.value]) | any(. == $e.value))
    else false end;
all($f | flat([]); known(.))
JQ
}

CONFIG_WARNED=0

config_path() {
  local home
  case $1 in
    team) printf '%s\n' "${DECROSSING_TEAM_CONFIG:-$CLAUDE_PLUGIN_ROOT/decrossing.yaml}" ;;
    user) home=$(dx_home) || return 7; printf '%s/config.yaml\n' "$home" ;;
    session) home=$(dx_home) || return 7; printf '%s/sessions/%s.yaml\n' "$home" "$2" ;;
  esac
}

config_read_file() {
  if [[ ! -s $1 ]]; then
    printf '{}\n'
    return 0
  fi
  codec_yaml_to_json <"$1"
}

config_validate() {
  jq -en --argjson d "$CONFIG_DEFAULTS" --argjson f "$1" "$(config_flat_def) $(config_valid_def)" >/dev/null 2>&1 || {
    dx_log error "invalid config value"
    return 2
  }
}

config_user_part() {
  local path=$1 json=$2 stripped team
  stripped=$(jq -c --argjson s "$CONFIG_SESSION_KEYS" "$(config_flat_def)"'
    [flat([]) | .path | select((join(".")) as $k | $s | any(. == $k) | not)] as $team
    | {team: ($team | map(join("."))), doc: delpaths($team)}' <<<"$json") || return 2
  team=$(jq -r '.team | join(", ")' <<<"$stripped")
  if [[ -n $team ]] && (( ! CONFIG_WARNED )); then
    dx_log warn "team rule ignored in $path: $team"
    CONFIG_WARNED=1
  fi
  stripped=$(jq -c '.doc' <<<"$stripped")
  config_validate "$stripped" || return 2
  printf '%s\n' "$stripped"
}

config_load() {
  local sid=${1:-} team user session
  team=$(config_read_file "$(config_path team)") || return 2
  config_validate "$team" || return 2
  user=$(config_read_file "$(config_path user)") || return 2
  user=$(config_user_part "$(config_path user)" "$user") || return 2
  session='{}'
  if [[ -n $sid ]]; then
    session=$(config_read_file "$(config_path session "$sid")") || return 2
    session=$(config_user_part "$(config_path session "$sid")" "$session") || return 2
  fi
  jq -cn --argjson d "$CONFIG_DEFAULTS" --argjson t "$team" --argjson u "$user" --argjson s "$session" '$d * $t * $u * $s'
}

config_key_known() {
  jq -en --arg k "$1" --argjson d "$CONFIG_DEFAULTS" "$(config_flat_def)"'[$d | flat([]) | .path | join(".")] | any(. == $k)' >/dev/null
}

config_is_session_key() {
  jq -en --arg k "$1" --argjson s "$CONFIG_SESSION_KEYS" '$s | any(. == $k)' >/dev/null
}

config_get() {
  local key=$1 sid=${2:-} merged
  config_key_known "$key" || return 1
  merged=$(config_load "$sid") || return 2
  jq -c --arg k "$key" 'getpath($k | split("."))' <<<"$merged"
}

config_set() {
  local key=$1 value=$2 level=$3 sid=${4:-} path cur doc
  config_key_known "$key" || return 1
  config_is_session_key "$key" || return 2
  case $level in
    user) path=$(config_path user) || return 7 ;;
    session)
      [[ -n $sid ]] || return 4
      path=$(config_path session "$sid") || return 7
      ;;
  esac
  cur=$(config_read_file "$path") || return 2
  doc=$(jq -c --arg k "$key" --argjson v "$(jq -cn --arg v "$value" 'try ($v | fromjson) catch $v')" 'setpath($k | split("."); $v)' <<<"$cur") || return 2
  config_validate "$doc" || return 2
  codec_json_to_yaml <<<"$doc" | dx_atomic_write "$path"
}

config_scope_empty() {
  jq -e '(.scope.groups | length == 0) and (.scope.projects | length == 0)' >/dev/null <<<"$1"
}

cmd_config() {
  local op=${1:-} key=${2:-} sid level=session
  sid=$(dx_session_id 2>/dev/null || true)
  case $op in
    get) config_get "$key" "$sid" ;;
    set)
      [[ ${4:-} == --user ]] && level=user
      config_set "$key" "${3-}" "$level" "$sid"
      ;;
    *) return 1 ;;
  esac
}
