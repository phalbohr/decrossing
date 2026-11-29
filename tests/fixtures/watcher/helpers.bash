mkrec() {
  local pid=$1 iid=$2 ref=$3 fixture=$4 note_id=$5 author=$6 created=$7 updated=${8:-$7} doc note
  doc=$(codec_yaml_to_json < "$REPO_ROOT/tests/fixtures/intents/$fixture.yaml")
  note=$(jq -nc --argjson n "$note_id" --argjson a "$author" --arg c "$created" --arg u "$updated" '{id: $n, author: {id: $a, username: "u\($a)", name: "User \($a)"}, created_at: $c, updated_at: $u}')
  intent_record "{\"project_id\":$pid,\"iid\":$iid}" "$ref" "$note" "$doc" "$(config_load s1)"
}

intents_map() {
  local rec out='{}'
  for rec in "$@"; do
    out=$(jq -c --argjson r "$rec" '. + {("\($r.feature.project_id)-\($r.feature.iid)"): {record: $r, updated_at: $r.updated_at, observed_at: $r.updated_at}}' <<<"$out")
  done
  printf '%s\n' "$out"
}

repo_entry() {
  jq -nc --arg p "$1" --arg b "$2" --argjson i "$3" --arg s "$4" '{path: $p, project_id: null, service: $s, in_scope: true, branch: $b, branch_iid: $i, remote_path: null, feature: null}'
}

eval_input() {
  local repos=$1 intents=$2 scan=${3:-'{"complete":true,"started_at":"2026-11-27T10:10:00.000Z","no_access":false,"errors":[],"broken":[]}'} threads=${4:-'{}'} known=${5:-'{}'} locks=${6:-'{}'} late_notes=${7:-'{}'}
  jq -nc --argjson r "$repos" --argjson i "$intents" --argjson s "$scan" --argjson t "$threads" --argjson k "$known" --argjson l "$locks" --argjson n "$late_notes" --argjson c "$(config_load s1)" \
    '{now: "2026-11-27T10:15:00.000Z", config: $c, session_id: "s1", repos: $r, intents: $i, scan: $s, threads: $t, late_notes: $n, known: $k, locks: $l}'
}
