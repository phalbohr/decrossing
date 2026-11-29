R1='user-service / endpoints / PATCH /api/v1/users/{}/roles'
EF='{"project_id":101,"iid":1}'
LF='{"project_id":102,"iid":1}'

check_once() {
  printf '%s\n' "$*" >> "$BATS_TEST_TMPDIR/check_once.log"
  if [[ -f $BATS_TEST_TMPDIR/check_once.out ]]; then
    cat "$BATS_TEST_TMPDIR/check_once.out"
  else
    printf '{}\n'
  fi
}

write_state() {
  local sid=$1 own=$2 ownref=$3 with=$4 withref=$5 thread=${6:-null}
  jq -nc --arg s "$sid" --argjson own "$own" --arg ownref "$ownref" --argjson with "$with" --arg withref "$withref" --argjson th "$thread" --arg k "$(conflict_key)" --arg r "$R1" \
    '{session_id: $s, features: [{feature: $own, ref: $ownref, conflicts: [{conflict_id: $k, with: $with, with_ref: $withref, resources: [$r], thread: $th}]}]}' | state_write "$sid"
}

conflict_key() {
  compare_conflict_id "$EF" "$LF" "$(jq -nc --arg r "$R1" '[$r]')"
}

entry_json() {
  jq -nc --arg k "$(conflict_key)" --arg r "$R1" --argjson e "$EF" --argjson l "$LF" '{conflict_id: $k, resources: [$r], early: $e, late: $l}'
}

thread_ref() {
  jq -nc --arg d "$1" '{project_id: 101, iid: 1, discussion_id: $d}'
}

cfg() {
  config_load "${1:-s1}"
}

ctx_now() {
  negotiate_context "$EF" "$LF" "$(cfg)"
}

own_thread() {
  local discussions found
  discussions=$(scan_threads "$EF")
  found=$(protocol_find_thread "$discussions" "$(conflict_key)" "$EF" "$LF" "$(ctx_now)")
  jq -c '.thread' <<<"$found"
}

thread_state() {
  jq -r '.state' <<<"$(own_thread)"
}

write_yaml() {
  printf '%s\n' "$2" > "$BATS_TEST_TMPDIR/$1.yaml"
  printf '%s\n' "$BATS_TEST_TMPDIR/$1.yaml"
}

intent_body() {
  gitlab_notes "$1" "$2" | jq -r --argjson id "$3" '.[] | select(.id == $id) | .body'
}

put_count() {
  fl_requests | grep -c '^PUT projects/.*/notes/'
}

thread_count() {
  gitlab_discussions 101 1 | jq '[.[] | select(.individual_note != true)] | length'
}
