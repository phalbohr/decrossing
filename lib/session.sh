session_field() {
  jq -r --arg k "$2" '.[$k] // empty' <<<"$1" 2>/dev/null || true
}

session_start() {
  local input sid cwd config home pid root
  input=$(cat)
  sid=$(session_field "$input" session_id)
  cwd=$(session_field "$input" cwd)
  [[ -n $sid ]] || return 0
  config=$(config_load "$sid" 2>/dev/null) || return 0
  if [[ $(jq -r '.paused' <<<"$config") == true ]] || config_scope_empty "$config"; then
    return 0
  fi
  if [[ -n ${CLAUDE_ENV_FILE:-} ]]; then
    printf 'export DECROSSING_SESSION_ID=%s\n' "$sid" >> "$CLAUDE_ENV_FILE" 2>/dev/null || true
  fi
  home=$(dx_home) || return 0
  pid=$(jq -r '.pid // empty' "$home/run/$sid.json" 2>/dev/null || true)
  if [[ -n $pid ]] && dx_pid_alive "$pid"; then
    return 0
  fi
  root=${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
  nohup "$root/bin/decrossing" watcher run --session "$sid" --cwd "${cwd:-$PWD}" </dev/null >> "$home/log/$sid.log" 2>&1 &
  disown 2>/dev/null || true
  return 0
}

session_release_locks() {
  local sid=$1 home=$2 dir owner
  for dir in "$home"/features/*.lock; do
    [[ -d $dir ]] || continue
    owner=$(jq -r '.session_id // empty' "$dir/owner.json" 2>/dev/null || true)
    if [[ $owner == "$sid" ]]; then
      rm -f "$dir/owner.json"
      rmdir "$dir" 2>/dev/null || true
    fi
  done
}

session_end() {
  local input sid home pid waited=0
  input=$(cat)
  sid=$(session_field "$input" session_id)
  [[ -n $sid ]] || return 0
  home=$(dx_home) || return 0
  pid=$(jq -r '.pid // empty' "$home/run/$sid.json" 2>/dev/null || true)
  if [[ -n $pid ]] && dx_pid_alive "$pid"; then
    kill -TERM "$pid" 2>/dev/null || true
    while dx_pid_alive "$pid" && (( waited < 50 )); do
      sleep 0.1
      waited=$((waited + 1))
    done
    if dx_pid_alive "$pid"; then
      kill -KILL "$pid" 2>/dev/null || true
      session_release_locks "$sid" "$home"
    fi
  fi
  state_delete_session "$sid"
  return 0
}
