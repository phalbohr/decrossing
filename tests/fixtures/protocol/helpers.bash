CONF=conf-8a41c09e7d2b
EF='{"project_id":101,"iid":1}'
LF='{"project_id":102,"iid":1}'
R1='user-service / endpoints / PATCH /api/v1/users/{}/roles'
T0=2026-11-27T10:00:00.000Z

intent_ops_for() {
  jq -c --arg r "$2" '[.[] | select(.feature == $r)] | .[0] // {}' <<<"$1"
}

intent_ops_status() {
  local file
  file="$BATS_TEST_TMPDIR/ops-$(jq -r '.ref | gsub("[^a-zA-Z0-9]"; "_")' <<<"$1")"
  if [[ -f $file ]]; then
    cat "$file"
  else
    printf '[]\n'
  fi
}

set_ops() {
  printf '%s\n' "$2" > "$BATS_TEST_TMPDIR/ops-$(jq -rn --arg r "$1" '$r | gsub("[^a-zA-Z0-9]"; "_")')"
}

at() {
  jq -rn --argjson s "$1" '1795773600 + $s | strftime("%Y-%m-%dT%H:%M:%S.000Z")'
}

mk_record() {
  local ref=$1 feature=$2 note_id=$3 author=$4 created=$5 updated=${6:-$5}
  jq -nc --arg ref "$ref" --argjson f "$feature" --argjson n "$note_id" --argjson a "$author" --arg c "$created" --arg u "$updated" '{
    feature: $f, ref: $ref, issue_state: "opened", note_id: $n, author: {id: $a, username: "u\($a)", name: "User \($a)"},
    created_at: $c, updated_at: $u, status: "active", branch: "1-x", entries: [], agreed: [], doc: {}}'
}

mk_ctx() {
  local early=${1:-$(mk_record user-service#1 "$EF" 2000 77 "$(at 0)")} late=${2:-$(mk_record frontend#1 "$LF" 2001 78 "$(at 1)")}
  jq -nc --argjson e "$early" --argjson l "$late" '{early: $e, late: $l, config: {max_counter_rounds: 2, message_max_bytes: 16384}}'
}

based_on() {
  jq -c '[.early, .late] | map({feature: .ref, intent_note_id: .note_id, updated_at: .updated_at})' <<<"$1"
}

mk_doc() {
  local side=$1 extra=${2:-'{}'} sender
  sender=$EF
  [[ $side == late ]] && sender=$LF
  jq -nc --arg k "$CONF" --argjson s "$sender" --argjson x "$extra" '{protocol_version: 1, conflict_id: $k, sender: $s} + $x'
}

mk_note() {
  local id=$1 author=$2 secs=$3 marker=$4 doc=$5 edited=${6:-null} body
  body=$(codec_note_build "$marker" <<<"$doc")
  jq -nc --argjson id "$id" --argjson a "$author" --arg t "$(at "$secs")" --arg b "$body" --argjson e "$edited" \
    '{id: $id, body: $b, author: {id: $a}, created_at: $t, updated_at: $t, last_edited_by: $e, system: false}'
}

conflict_doc() {
  mk_doc early "$(jq -nc --argjson e "$EF" --argjson l "$LF" --arg r "$R1" '{early: $e, late: $l, conflict: [$r]}')"
}

proposal_doc() {
  local round=$1 ctx=$2
  mk_doc early "$(jq -nc --argjson r "$round" --argjson b "$(based_on "$ctx")" --arg c "$R1" '{
    round: $r, based_on: $b, conflict: [$c], strategy: "contract_first", contract: "PATCH roles", order: "owner first",
    intent_changes: [{feature: "user-service#1", add_agreed: [{resource: $c, owner: "user-service#1", consumer: "frontend#1"}]},
                     {feature: "frontend#1", add_agreed: [{resource: $c, owner: "user-service#1", consumer: "frontend#1"}]}]}')"
}

mk_disc() {
  local id=$1
  shift
  printf '%s\n' "$@" | jq -sc --arg id "$id" '{id: $id, individual_note: false, notes: .}'
}

base_notes() {
  local ctx=$1
  mk_note 3000 77 10 decross:conflict "$(conflict_doc)"
}

replay_notes() {
  local ctx=$1
  shift
  protocol_replay "$(mk_disc d1 "$@")" "$ctx"
}

jqr() {
  jq -r "$1" <<<"$output"
}

NOTES=()
NID=3000
NT=10

reset_notes() {
  NOTES=()
  NID=3000
  NT=10
}

add() {
  local author=$1 marker=$2 doc=$3 edited=${4:-null}
  NOTES+=("$(mk_note "$NID" "$author" "$NT" "$marker" "$doc" "$edited")")
  NID=$((NID + 1))
  NT=$((NT + 1))
}

next_id() {
  printf '%s\n' "$NID"
}

start() {
  add 77 decross:conflict "$(conflict_doc)"
}

ready_both() {
  add 77 decross:ready "$(mk_doc early)"
  add 78 decross:ready "$(mk_doc late)"
}

propose() {
  add 77 "decross:proposal round=$1" "$(proposal_doc "$1" "$2")"
}

accept_late() {
  add 78 decross:accept "$(mk_doc late "{\"in_reply_to\": $1}")"
}

counter_late() {
  add 78 "decross:counter round=$1" "$(mk_doc late "{\"round\": $1, \"in_reply_to\": $2, \"reason\": \"no\", \"alternative\": \"other\"}")"
}

decision_ai() {
  local side=$1 author=$2 pid=$3
  add "$author" decross:decision "$(mk_doc "$side" "{\"in_reply_to\": $pid}")"
}

escalate_by() {
  local side=$1 author=$2 reason=${3:-human}
  add "$author" decross:escalate "$(mk_doc "$side" "{\"reason\": \"$reason\"}")"
}

manual_first() {
  local side=$1 author=$2 ctx=$3
  add "$author" decross:decision "$(mk_doc "$side" "$(jq -nc --argjson b "$(based_on "$ctx")" --arg c "$R1" '{
    resolution: "talk", based_on: $b, conflict: [$c],
    intent_changes: [{feature: "frontend#1", add_agreed: [{resource: $c, owner: "user-service#1", consumer: "frontend#1"}]}]}')")"
}

closed_by() {
  local side=$1 author=$2
  add "$author" decross:closed "$(mk_doc "$side" '{"reason": "resolved"}')"
}

run_replay() {
  run --separate-stderr protocol_replay "$(mk_disc d1 "${NOTES[@]}")" "$1"
}
