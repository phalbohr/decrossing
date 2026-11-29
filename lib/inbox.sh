inbox_clean() {
  printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9._#/=:-' '_'
}

inbox_format() {
  local event=$1 conflict=${2:-} ref=$3 extra=${4:-} line
  line="decrossing: state changed ($(inbox_clean "$event"), feature $(inbox_clean "$ref")"
  if [[ -n $conflict ]]; then
    line+=", conflict $(inbox_clean "$conflict")"
  fi
  if [[ -n $extra ]]; then
    line+=", $(inbox_clean "$extra")"
  fi
  line+="); run \`decrossing status\`"
  printf '%s\n' "$line"
}

inbox_log_path() {
  local home
  home=$(dx_home) || return 7
  printf '%s/events/%s.%s\n' "$home" "$1" "$2"
}

inbox_alive() {
  if [[ ${DECROSSING_INBOX:-socket} == file ]] || [[ -z ${DX_WATCHER_SOCKET:-} ]]; then
    return 0
  fi
  [[ -S $DX_WATCHER_SOCKET ]]
}

inbox_socket_send() {
  local line=$1 payload
  payload=$(DX_TOK=$DX_WATCHER_TOKEN jq -cn --arg l "$line" '{type: "auth", token: env.DX_TOK}, {type: "user", message: {role: "user", content: $l}}') || return 1
  printf '%s\n' "$payload" | dx_timeout 3 nc -U -w 1 "$DX_WATCHER_SOCKET" >/dev/null 2>&1 || return 1
}

inbox_send() {
  local line=$1 sid log
  sid=$(dx_session_id) || return 1
  log=$(inbox_log_path "$sid" log) || return 1
  printf '%s\n' "$line" >> "$log" || return 1
  if [[ ${DECROSSING_INBOX:-socket} == file ]] || [[ -z ${DX_WATCHER_SOCKET:-} ]] || [[ -z ${DX_WATCHER_TOKEN:-} ]]; then
    return 0
  fi
  if ! inbox_socket_send "$line"; then
    dx_log warn "inbox socket send failed"
    return 1
  fi
}

inbox_size() {
  if [[ -f $1 ]]; then
    wc -c < "$1" | tr -d ' '
  else
    printf '0\n'
  fi
}

inbox_wait() {
  local sid=$1 timeout=${2:-3600} log offset_file offset size start=$SECONDS
  log=$(inbox_log_path "$sid" log) || return 1
  offset_file=$(inbox_log_path "$sid" offset) || return 1
  while :; do
    offset=$(cat "$offset_file" 2>/dev/null || printf '0')
    size=$(inbox_size "$log")
    if (( size > offset )); then
      tail -c +$((offset + 1)) "$log" | head -c $((size - offset))
      printf '%s\n' "$size" | dx_atomic_write "$offset_file"
      return 0
    fi
    if (( SECONDS - start >= timeout )); then
      return 124
    fi
    sleep 1
  done
}

inbox_mark_seen() {
  local sid=$1 log seen
  log=$(inbox_log_path "$sid" log) || return 1
  seen=$(inbox_log_path "$sid" seen) || return 1
  inbox_size "$log" | dx_atomic_write "$seen"
}

inbox_unread() {
  local sid=$1 log seen offset
  log=$(inbox_log_path "$sid" log) || return 1
  seen=$(inbox_log_path "$sid" seen) || return 1
  offset=$(cat "$seen" 2>/dev/null || printf '0')
  if [[ -f $log ]]; then
    tail -c +$((offset + 1)) "$log" | grep -c '' || true
  else
    printf '0\n'
  fi
}

cmd_wait() {
  local timeout=3600 sid home pid
  while (( $# > 0 )); do
    case $1 in
      --timeout) timeout=${2:-}; shift 2 || return 1 ;;
      *) return 1 ;;
    esac
  done
  [[ $timeout =~ ^[0-9]+$ ]] || return 1
  sid=$(dx_session_id) || return 4
  home=$(dx_home) || return 7
  pid=$(jq -r '.pid // empty' "$home/run/$sid.json" 2>/dev/null)
  if [[ -z $pid ]] || ! dx_pid_alive "$pid"; then
    dx_log error "watcher not running; start a new session or run decrossing watcher start in a terminal"
    return 4
  fi
  inbox_wait "$sid" "$timeout"
}
