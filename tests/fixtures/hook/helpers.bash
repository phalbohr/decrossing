hs_init() {
  local sid=${1:-s1} extra=${2:-'{}'}
  mkdir -p "$DECROSSING_HOME/state" "$DECROSSING_HOME/features" "$DECROSSING_HOME/run" "$DECROSSING_HOME/log"
  jq -nc --arg sid "$sid" --arg now "$DECROSSING_NOW" --argjson x "$extra" '{
    format: 1, session_id: $sid, written_at: $now, watcher_pid: 1, paused: false,
    config: {paused: false, scope_empty: false, hook_mode: "deny", push_check: true, branch_pattern: "^(?:[\\w-]+/)?(\\d+)-", state_max_age_s: 30, hook_fallback_min_interval_s: 10, bash_allow: [], block_mode: "service"},
    connection: {status: "online", last_full_scan_complete: true, scan_errors: [], broken_intents: []},
    notices: {unread: 0, last_event_at: null}, repos: [], features: []} * $x' > "$DECROSSING_HOME/state/$sid.json"
}

hs_edit() {
  local sid=$1 filter=$2
  shift 2
  jq -c "$@" "$filter" "$DECROSSING_HOME/state/$sid.json" > "$DECROSSING_HOME/state/$sid.json.tmp"
  mv "$DECROSSING_HOME/state/$sid.json.tmp" "$DECROSSING_HOME/state/$sid.json"
}

hs_repo() {
  local sid=$1 path=$2 branch=$3 service=$4 in_scope=${5:-true} iid=${6:-1}
  hs_edit "$sid" '.repos += [{path: $p, project_id: 102, service: $s, in_scope: $sc, branch: $b, branch_iid: $i, remote_path: null, feature: null}]' \
    --arg p "$path" --arg b "$branch" --arg s "$service" --argjson sc "$in_scope" --argjson i "$iid"
}

hs_feature() {
  local sid=$1 path=$2 ref=$3 intent=${4:-published} extra=${5:-'{}'}
  hs_edit "$sid" '.features += [({feature: {project_id: 102, iid: 1}, ref: $r, branch: "b", repos: [$p], services: ["frontend", "user-service"], intent: $i,
    intent_version: {note_id: 10, updated_at: "2026-11-27T09:00:00.000Z"}, checked_intent: {note_id: 10, updated_at: "2026-11-27T09:00:00.000Z"},
    never_checked: false, lock: "owner", conflicts: []} * $x)]' --arg p "$path" --arg r "$ref" --arg i "$intent" --argjson x "$extra"
}

hs_conflict() {
  local sid=$1 with_ref=$2 blocked=${3:-'["frontend"]'} pending=${4:-reply}
  hs_edit "$sid" '.features[-1].conflicts += [{conflict_id: "conf-8a41c09e7d2b", with: {project_id: 101, iid: 1}, with_ref: $w, with_branch: "1-roles", with_author: "Dev B", with_mrs_merged: false,
    resources: ["user-service / endpoints / PATCH /api/v1/users/{}/roles"],
    entries: [{resource: "r", mine: {id: "user-service / endpoints / PATCH /api/v1/users/{}/roles", relation: "uses"}, theirs: {id: "user-service / endpoints / PATCH /api/v1/users/{}/roles", relation: "owns"}}],
    blocked_services: $b, thread: null, thread_state: "proposed", pending: $p, found_at: "2026-11-27T09:00:00.000Z", source: "full"}]' --arg w "$with_ref" --argjson b "$blocked" --arg p "$pending"
}

edit_input() {
  jq -nc --arg s "$1" --arg c "$2" --arg f "$3" '{session_id: $s, cwd: $c, tool_name: "Edit", tool_input: {file_path: $f, old_string: "a", new_string: "b"}}'
}

write_input() {
  jq -nc --arg s "$1" --arg c "$2" --arg f "$3" '{session_id: $s, cwd: $c, tool_name: "Write", tool_input: {file_path: $f, content: "x"}}'
}

bash_input() {
  jq -nc --arg s "$1" --arg c "$2" --arg m "$3" '{session_id: $s, cwd: $c, tool_name: "Bash", tool_input: {command: $m, description: "d"}}'
}

hook_run() {
  run bash -c 'printf "%s" "$1" | "$2" hook pre-tool-use' _ "$1" "$REPO_ROOT/bin/decrossing"
}

blocked_repo() {
  local dir=$1 branch=${2:-1-user-roles-card}
  make_repo "$dir" sandbox/services/frontend "$branch"
  dir=$(cd "$dir" && pwd -P)
  hs_init s1
  hs_repo s1 "$dir" "$branch" frontend true 1
  hs_feature s1 "$dir" frontend#1 published
  hs_conflict s1 user-service#1
  printf '%s\n' "$dir"
}
