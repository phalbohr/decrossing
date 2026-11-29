intent_validate() {
  local version status
  version=$(jq -r '.schema_version // empty' <<<"$1")
  if [[ $version != 1 ]]; then
    printf 'unknown_schema\n' >&2
    return 2
  fi
  status=$(jq -r '.status // empty' <<<"$1")
  if [[ $status != active && $status != released ]]; then
    printf 'invalid_schema\n' >&2
    return 2
  fi
}

intent_record() {
  jq -nc --argjson f "$1" --arg ref "$2" --argjson n "$3" --argjson d "$4" '{
    feature: $f, ref: $ref, issue_state: "opened", note_id: $n.id, author: $n.author,
    created_at: $n.created_at, updated_at: $n.updated_at, status: $d.status, branch: $d.branch,
    entries: ([$d.services | to_entries[] | .key as $s | .value | to_entries[] | .key as $t | .value | to_entries[]
      | .key as $rel | .value[] | {id: "\($s) / \($t) / \(if type == "object" then .resource else . end)", service: $s, type: $t, relation: $rel,
        used_by: (if type == "object" then (.used_by // null) else null end), text: (if type == "object" then .resource else . end)}]),
    agreed: ($d.agreed // []), doc: $d}'
}
