_lock_dir() {
  local home
  home=$(dx_home) || return 7
  printf '%s/features/%s.lock\n' "$home" "$1"
}

_lock_mtime() {
  stat -f %m "$1" 2>/dev/null || stat -c %Y "$1"
}

lock_status() {
  local key=$1 sid=$2 dir owner owner_sid pid mtime now
  dir=$(_lock_dir "$key") || return 7
  if [[ ! -d $dir ]]; then
    printf 'none\n'
    return 0
  fi
  owner=$(jq -c '.' "$dir/owner.json" 2>/dev/null) || owner=
  if [[ -z $owner ]]; then
    mtime=$(_lock_mtime "$dir") || return 7
    now=$(date +%s)
    if (( now - mtime > 5 )); then
      printf 'abandoned\n'
    else
      printf 'follower\n'
    fi
    return 0
  fi
  pid=$(jq -r '.pid // empty' <<<"$owner")
  if ! dx_pid_alive "$pid"; then
    printf 'abandoned\n'
    return 0
  fi
  owner_sid=$(jq -r '.session_id // empty' <<<"$owner")
  if [[ -n $sid && $owner_sid == "$sid" ]]; then
    printf 'owner\n'
  else
    printf 'follower\n'
  fi
}

lock_acquire() {
  local key=$1 sid=$2 pid=$3 dir status owner
  [[ $pid =~ ^[0-9]+$ ]] || return 2
  dir=$(_lock_dir "$key") || return 7
  for _ in 1 2 3; do
    if mkdir "$dir" 2>/dev/null; then
      owner=$(jq -nc --arg s "$sid" --argjson p "$pid" --arg h "$(hostname)" --arg t "$(dx_now)" \
        '{session_id: $s, pid: $p, host: $h, acquired_at: $t}') || return 7
      printf '%s\n' "$owner" | dx_atomic_write "$dir/owner.json" || return 7
      printf 'acquired\n'
      return 0
    fi
    status=$(lock_status "$key" "$sid") || return 7
    case $status in
      owner)
        printf 'mine\n'
        return 0
        ;;
      follower)
        printf 'other\n'
        return 4
        ;;
      abandoned)
        printf 'abandoned\n'
        return 4
        ;;
    esac
  done
  return 7
}

lock_require() {
  local key=$1 sid=$2
  [[ $(lock_status "$key" "$sid") == owner ]] || return 4
}

lock_release() {
  local key=$1 sid=$2 dir
  lock_require "$key" "$sid" || return 4
  dir=$(_lock_dir "$key") || return 7
  rm -f "$dir/owner.json" && rmdir "$dir"
}

_lock_watcher_lists() {
  local key=$1 home file sid pid
  home=$(dx_home) || return 7
  for file in "$home"/state/*.json; do
    [[ -e $file ]] || continue
    sid=$(basename "$file" .json)
    [[ $sid == *.hook ]] && continue
    pid=$(jq -r '.pid // empty' "$home/run/$sid.json" 2>/dev/null) || continue
    dx_pid_alive "$pid" || continue
    if jq -e --arg k "$key" 'any(.features[]?; "\(.feature.project_id)-\(.feature.iid)" == $k)' "$file" >/dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

lock_unlock() {
  local key=$1 dir st removed
  dir=$(_lock_dir "$key") || return 7
  [[ -d $dir ]] || return 1
  st=$(lock_status "$key" "") || return 7
  [[ $st == abandoned ]] || return 4
  _lock_watcher_lists "$key" && return 4
  removed="$(dirname "$dir")/$key.lock.removed.$$"
  mv "$dir" "$removed" 2>/dev/null || return 4
  rm -rf "$removed"
}
