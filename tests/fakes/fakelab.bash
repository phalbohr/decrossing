fl_init() {
  mkdir -p "$FAKE_GLAB_DIR/issues" "$FAKE_GLAB_DIR/discussions" "$FAKE_GLAB_DIR/mrs"
  printf '[]\n' > "$FAKE_GLAB_DIR/users.json"
  printf '[]\n' > "$FAKE_GLAB_DIR/groups.json"
  printf '[]\n' > "$FAKE_GLAB_DIR/projects.json"
  printf '77\n' > "$FAKE_GLAB_DIR/current_user"
  printf '1795773600\n' > "$FAKE_GLAB_DIR/clock"
  printf '1000\n' > "$FAKE_GLAB_DIR/next_id"
  : > "$FAKE_GLAB_DIR/faults.tsv"
  : > "$FAKE_GLAB_DIR/requests.log"
}

fl_append() {
  local file=$1 json=$2 current out
  current=$(cat "$file" 2>/dev/null || printf '[]')
  out=$(jq -c --argjson v "$json" '. + [$v]' <<<"$current") || return 1
  printf '%s\n' "$out" > "$file"
}

fl_current() {
  cat "$FAKE_GLAB_DIR/current_user"
}

fl_call() {
  local user=$1 method=$2 path=$3 body=$4 tmp="$FAKE_GLAB_DIR/body.tmp" rc
  jq -Rs '{body: .}' "$body" > "$tmp"
  FAKE_GLAB_USER=$user "$DECROSSING_GLAB" api -X "$method" --input "$tmp" "$path"
  rc=$?
  rm -f "$tmp"
  return $rc
}

fl_user() {
  fl_append "$FAKE_GLAB_DIR/users.json" "$(jq -nc --argjson id "$1" --arg u "$2" --arg n "$3" '{id: $id, username: $u, name: $n}')"
}

fl_group() {
  local id=$1 path=$2 ids
  shift 2
  ids=$(jq -nc '$ARGS.positional | map(tonumber)' --args "$@")
  fl_append "$FAKE_GLAB_DIR/groups.json" "$(jq -nc --argjson id "$id" --arg p "$path" --argjson ids "$ids" '{id: $id, full_path: $p, projects: $ids}')"
}

fl_project() {
  local id=$1 path=$2 previous
  shift 2
  previous=$(jq -nc '$ARGS.positional' --args "$@")
  fl_append "$FAKE_GLAB_DIR/projects.json" "$(jq -nc --argjson id "$id" --arg p "$path" --arg n "${path##*/}" --argjson prev "$previous" \
    '{id: $id, name: $n, path_with_namespace: $p, previous_paths: $prev}')"
}

fl_issue() {
  local pid=$1 iid=$2 title=$4 user
  user=$(jq -c --argjson id "$3" '[.[] | select(.id == $id)] | .[0]' "$FAKE_GLAB_DIR/users.json")
  fl_append "$FAKE_GLAB_DIR/issues/$pid.json" "$(jq -nc --argjson pid "$pid" --argjson iid "$iid" --argjson author "$user" --arg title "$title" \
    '{id: ($pid * 1000 + $iid), iid: $iid, project_id: $pid, state: "opened", confidential: false, title: $title, author: $author, assignees: [$author]}')"
}

fl_issue_update() {
  local file="$FAKE_GLAB_DIR/issues/$1.json" out
  out=$(jq -c --argjson iid "$2" "map(if .iid == \$iid then ($3) else . end)" "$file") || return 1
  printf '%s\n' "$out" > "$file"
}

fl_note() {
  fl_call "${4:-$(fl_current)}" POST "projects/$1/issues/$2/notes" "$3"
}

fl_discussion() {
  fl_call "${4:-$(fl_current)}" POST "projects/$1/issues/$2/discussions" "$3"
}

fl_reply() {
  fl_call "${5:-$(fl_current)}" POST "projects/$1/issues/$2/discussions/$3/notes" "$4"
}

fl_edit_note() {
  fl_call "${5:-$(fl_current)}" PUT "projects/$1/issues/$2/notes/$3" "$4"
}

fl_resolve() {
  "$DECROSSING_GLAB" api -X PUT "projects/$1/issues/$2/discussions/$3?resolved=true"
}

fl_fault() {
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:--1}" >> "$FAKE_GLAB_DIR/faults.tsv"
}

fl_tick() {
  local now
  now=$(cat "$FAKE_GLAB_DIR/clock")
  printf '%s\n' "$((now + $1))" > "$FAKE_GLAB_DIR/clock"
}

fl_requests() {
  cat "$FAKE_GLAB_DIR/requests.log"
}
