protocol_jq_lib() {
  cat <<'JQ'
def norm_t:
  if . == null then null
  elif test("\\.[0-9]+Z$") then sub("\\.(?<f>[0-9]+)Z$"; "." + ((.f + "000")[0:3]) + "Z")
  else sub("Z$"; ".000Z") end;
def edited($n): $n.last_edited_by != null;
def is_int: type == "number" and . == floor;
def is_str: type == "string";
def is_feat: type == "object" and (.project_id | is_int) and (.iid | is_int);
def feat_eq($a; $b): $a.project_id == $b.project_id and $a.iid == $b.iid;
def strlist: type == "array" and all(.[]; is_str);
def other: if . == "early" then "late" else "early" end;
def side_of($th; $s): if feat_eq($s; $th.early) then "early" elif feat_eq($s; $th.late) then "late" else null end;
def strategies: ["one_owner", "contract_first", "split_resource", "compatible_extension", "new_version", "merge_order", "defer"];
def based_on_ok: type == "array" and length == 2 and all(.[]; type == "object" and (.feature | is_str) and (.intent_note_id | is_int) and (.updated_at | is_str));
def change_ok:
  type == "object" and (.feature | is_str)
  and all(.remove_owns, .add_owns, .remove_uses; . == null or strlist)
  and (.add_uses == null or (.add_uses | type == "array" and all(.[]; type == "object" and (.resource | is_str) and (.used_by == null or (.used_by | strlist)))))
  and (.add_agreed == null or (.add_agreed | type == "array" and all(.[]; type == "object" and (.resource | is_str) and (.owner | is_str) and (.consumer | is_str))));
def changes_ok: type == "array" and length <= 2 and all(.[]; change_ok);
def refs_ok($ctx): ([$ctx.early.ref, $ctx.late.ref] | map(select(. != null))) as $r | type == "array" and all(.[]; (.feature as $f | $r | index($f) != null) and all((.add_agreed // [])[]; (.owner as $o | $r | index($o) != null) and (.consumer as $c | $r | index($c) != null)));
def keys_of($t): ({
  conflict: ["early", "late", "conflict"],
  notify: ["thread"],
  ready: [],
  proposal: ["round", "based_on", "conflict", "intent_changes", "strategy", "contract", "order"],
  counter: ["round", "in_reply_to", "reason", "alternative"],
  accept: ["in_reply_to"],
  decision: ["in_reply_to", "resolution", "based_on", "conflict", "intent_changes"],
  escalate: ["reason", "details", "in_reply_to"],
  closed: ["reason"]
})[$t];
def schema_ok($t; $round):
  type == "object" and (.protocol_version == 1) and (.conflict_id | (is_str and test("^conf-[0-9a-f]{12}$"))) and (.sender | is_feat)
  and (if $t == "conflict" then (.early | is_feat) and (.late | is_feat) and (.conflict | (strlist and length > 0))
    elif $t == "notify" then (.thread | type == "object" and (.project_id | is_int) and (.iid | is_int) and (.discussion_id | is_str))
    elif $t == "ready" then true
    elif $t == "proposal" then (.round == $round) and (.based_on | based_on_ok) and (.conflict | (strlist and length > 0)) and (.intent_changes | changes_ok) and (.intent_changes | refs_ok($ctx))
      and (.strategy | (is_str and (. as $s | strategies | index($s) != null))) and (.contract | is_str) and (.order == null or (.order | is_str))
    elif $t == "counter" then (.round == $round) and (.in_reply_to | is_int) and (.reason | is_str) and (.alternative | is_str)
    elif $t == "accept" then (.in_reply_to | is_int)
    elif $t == "decision" then
      (if .resolution != null then (.resolution | is_str) and (.based_on | based_on_ok) and (.conflict | (strlist and length > 0)) and (.intent_changes | changes_ok) and (.intent_changes | refs_ok($ctx))
       else (.in_reply_to | is_int) end)
    elif $t == "escalate" then (.reason | is_str) and (.details == null or (.details | is_str)) and (.in_reply_to == null or (.in_reply_to | is_int))
    elif $t == "closed" then .reason == "resolved"
    else false end);
def clean($t): with_entries(select(.key as $k | (["protocol_version", "conflict_id", "sender"] + keys_of($t)) | index($k)));
def chg($rec; $bo):
  if $rec == null or $bo == null then "0"
  elif $rec.note_id == $bo.intent_note_id then (if ($rec.updated_at | norm_t) == ($bo.updated_at | norm_t) then null else ($rec.updated_at | norm_t) end)
  else ($rec.created_at | norm_t) end;
def entry_for($p; $rec): if $rec == null then null else ($p.based_on | map(select(.feature == $rec.ref)) | .[0]) end;
def valid_at($p; $time; $ctx):
  $p != null and all("early", "late"; . as $s | chg($ctx[$s]; entry_for($p; $ctx[$s])) as $c | $c == null or $c > ($time | norm_t));
def valid_now($p; $ctx):
  $p != null and all("early", "late"; . as $s | chg($ctx[$s]; entry_for($p; $ctx[$s])) == null);
def reset_proposal: .proposal_note_id = null | .proposal = null | .decisions = {early: null, late: null};
def mrec($e; $reason; $body; $type; $round; $side):
  {note_id: $e.note.id, discussion_id: $did, type: $type, round: $round, last_edited_by: ($e.note.last_edited_by // null),
   author_id: ($e.note.author.id // null), created_at: $e.note.created_at, sender: ($body.sender // null), side: $side,
   valid: ($reason == null), reason: $reason, body: $body};
def trans($th; $m; $ctx; $ops; $maxc):
  $m.side as $S | ($S | other) as $O | $th.state as $s | $m.type as $t | $m.body as $b | $m.round as $r | $m.note_id as $id | $m.created_at as $at
  | def bad: {reason: "invalid_transition"};
    def stale: {reason: "stale_based_on"};
    def good($x): {thread: $x};
  if $t == "escalate" and $s == "decided" then
    (if $b.reason == "apply_conflict" then good($th | .state = "escalated" | .escalated = true | reset_proposal) else bad end)
  elif $t == "escalate" and $s != "closed" then
    (if $s == "escalated" then good($th)
     else good($th | .state = "escalated" | .escalated = true
       | (if $s == "accepted" then .decisions = {early: null, late: null} elif $s == "manual_proposed" then reset_proposal else . end)) end)
  elif $t == "closed" and $s == "decided" then
    (if ($ops[($th.proposal_note_id | tostring)] // false) then good($th | .state = "closed") else bad end)
  elif $t == "closed" and $s != "closed" then good($th | .state = "closed")
  elif $s == "open" then
    (if $t == "ready" then
       (if $th.ready[$S] then bad else good($th | .ready[$S] = true | .state = (if .ready[$O] then "negotiating" else "open" end)) end)
     elif $t == "decision" and $b.resolution != null then
       good($th | .state = "manual_proposed" | .proposal_note_id = $id | .proposal = $b | .decisions[$S] = $id)
     else bad end)
  elif $s == "negotiating" then
    (if $t == "proposal" and $S == "early" and $r == $th.round + 1 then
       good($th | .state = "proposed" | .round = $r | .proposal_note_id = $id | .proposal = $b)
     else bad end)
  elif $s == "proposed" then
    (if $t == "accept" and $S == "late" and $b.in_reply_to == $th.proposal_note_id then
       (if valid_at($th.proposal; $at; $ctx) then good($th | .state = "accepted") else stale end)
     elif $t == "counter" and $S == "late" and $b.in_reply_to == $th.proposal_note_id and $r == $th.round then
       good($th | .state = "countered" | .counters += 1)
     else bad end)
  elif $s == "countered" then
    (if $t == "proposal" and $S == "early" and $r == $th.round + 1 and $th.counters < $maxc then
       good($th | .state = "proposed" | .round = $r | .proposal_note_id = $id | .proposal = $b)
     else bad end)
  elif $s == "accepted" then
    (if $t == "decision" and $b.resolution == null and $b.in_reply_to == $th.proposal_note_id and $th.decisions[$S] == null then
       (if valid_at($th.proposal; $at; $ctx) then good($th | .decisions[$S] = $id | .state = (if .decisions[$O] != null then "decided" else "accepted" end)) else stale end)
     else bad end)
  elif $s == "escalated" then
    (if $t == "decision" and $b.resolution != null then
       good($th | .state = "manual_proposed" | .proposal_note_id = $id | .proposal = $b | .decisions[$S] = $id)
     else bad end)
  elif $s == "manual_proposed" then
    (if $t == "decision" and $b.resolution == null and $th.decisions[$S] == null and $b.in_reply_to == $th.proposal_note_id then
       (if valid_at($th.proposal; $at; $ctx) then good($th | .decisions[$S] = $id | .state = "decided") else stale end)
     else bad end)
  else bad end;
def step($th; $m; $ctx; $ops; $maxc):
  trans($th; $m; $ctx; $ops; $maxc) as $x
  | if $x.reason == "invalid_transition"
       and ($th.messages | any(.valid and .type == $m.type and .side == $m.side and .round == $m.round and .body.in_reply_to == $m.body.in_reply_to))
       and ($m.type | IN("closed", "conflict", "notify") | not)
    then {thread: $th}
    else $x end;
def validate0($e; $th; $ctx; $ops; $maxc):
  $e.parse as $p
  | if $p.marker == null then {rec: mrec($e; "not_decross"; null; null; null; null)}
    else
      ($p.marker | ltrimstr("decross:")) as $t
      | ($p.round // null) as $r
      | if $p.ok != true then {rec: mrec($e; $p.error; null; $t; $r; null)}
        elif ($p.doc | schema_ok($t; $r) | not) or ($e.ids_ok == false) then {rec: mrec($e; "invalid_schema"; null; $t; $r; null)}
        else
          ($p.doc | clean($t)) as $b
          | (if $th == null then
               (if $t != "conflict" then null elif feat_eq($b.sender; $b.early) then "early" elif feat_eq($b.sender; $b.late) then "late" else null end)
             else side_of($th; $b.sender) end) as $side
          | def fail($why): {rec: mrec($e; $why; $b; $t; $r; $side)};
            if $th != null and $b.conflict_id != $th.conflict_id then fail("wrong_conflict_id")
            elif $side == null then fail(if $th == null and $t != "conflict" then "invalid_transition" else "sender_not_in_pair" end)
            elif $ctx[$side] == null or $ctx[$side].author.id != $e.note.author.id then fail("author_not_intent_author")
            elif ($e.note | has("last_edited_by") | not) then error("missing_last_edited_by")
            elif edited($e.note) then fail("edited")
            elif $th != null and $th.state == "closed" then fail("after_closed")
            elif $th == null then {rec: mrec($e; null; $b; $t; $r; $side)}
            else
              mrec($e; null; $b; $t; $r; $side) as $m
              | step($th; $m; $ctx; $ops; $maxc) as $x
              | if $x.reason != null then fail($x.reason) else {rec: $m, thread: $x.thread} end
            end
        end
    end;
def revert($th):
  if $th.state == "manual_proposed" then ($th | .state = (if .escalated then "escalated" else "open" end) | reset_proposal)
  else ($th | .state = "negotiating" | reset_proposal) end;
def moveback($th; $time; $ctx):
  if ($th.state | IN("proposed", "accepted", "manual_proposed")) and (valid_at($th.proposal; $time; $ctx) | not) then revert($th) else $th end;
def validate($e; $th; $ctx; $ops; $maxc):
  (if $th == null then null else moveback($th; $e.note.created_at; $ctx) end) as $t2
  | validate0($e; $t2; $ctx; $ops; $maxc) as $v
  | if $v.thread == null and $t2 != null then $v + {thread: $t2} else $v end;
def finalize($th; $ctx):
  if ($th.state | IN("proposed", "accepted", "manual_proposed")) and (valid_now($th.proposal; $ctx) | not) then revert($th)
  else $th end;
def replay($entries; $ctx; $ops; $maxc):
  validate($entries[0]; null; $ctx; $ops; $maxc) as $first
  | if ($first.rec.valid | not) or $first.rec.type != "conflict" then error("first_note_invalid")
    else
      $first.rec as $m
      | {conflict_id: $m.body.conflict_id, discussion_id: $did, first_note_id: $m.note_id, early: $m.body.early, late: $m.body.late,
         resources: $m.body.conflict, state: "open", ready: {early: false, late: false}, round: 0, counters: 0,
         proposal_note_id: null, proposal: null, decisions: {early: null, late: null}, escalated: false,
         last_message_at: $m.created_at, last_message_side: $m.side, messages: [$m], ignored: []} as $init
      | reduce $entries[1:][] as $e ($init;
          . as $th
          | validate($e; $th; $ctx; $ops; $maxc) as $v
          | if $v.rec.reason == "not_decross" then $th
            elif $v.rec.valid then
              ($v.thread | .messages += [$v.rec] | .last_message_at = $v.rec.created_at | .last_message_side = $v.rec.side)
            else $v.thread | .ignored += [{note_id: $v.rec.note_id, reason: $v.rec.reason}] end)
      | finalize(.; $ctx)
    end;
JQ
}

protocol_prog() {
  case $1 in
    replay)
      cat <<'JQ'
replay($entries; $ctx; $ops; $maxc)
JQ
      ;;
    validate)
      cat <<'JQ'
validate($e; $th; $ctx; $ops; $maxc) | .rec
JQ
      ;;
    valid_at)
      cat <<'JQ'
valid_at($p; $t; $ctx)
JQ
      ;;
    valid_now)
      cat <<'JQ'
valid_now($p; $ctx)
JQ
      ;;
    notify_ok)
      cat <<'JQ'
[$e[] | select(.parse.ok == true and .parse.marker == "decross:notify")
  | select(.parse.doc | schema_ok("notify"; null))
  | select(.parse.doc.conflict_id == $k)
  | . as $x
  | select(["early", "late"] | any(. as $s | $ctx[$s] != null and $ctx[$s].author.id == $x.note.author.id and feat_eq($x.parse.doc.sender; $ctx[$s].feature)))
  | {id: .note.id, thread: .parse.doc.thread}]
| sort_by(.id) | last
| . != null and (.thread.project_id == $t.project_id and .thread.iid == $t.iid and .thread.discussion_id == $t.discussion_id)
| if . then true else error("no") end
JQ
      ;;
  esac
}

protocol_jq() {
  local program=$1
  shift
  if [[ -z ${PROTOCOL_JQ_LIB:-} ]]; then
    PROTOCOL_JQ_LIB=$(protocol_jq_lib)
  fi
  jq -cn "$@" "$PROTOCOL_JQ_LIB
$program"
}

protocol_max_bytes() {
  jq -r '.config.message_max_bytes // 16384' <<<"$1"
}

protocol_max_counters() {
  jq -r '.config.max_counter_rounds // 2' <<<"$1"
}

protocol_parse_entries() {
  local discussion=$1 context=$2 max note body parsed
  local entries='[]'
  max=$(protocol_max_bytes "$context")
  while IFS= read -r note; do
    [[ -n $note ]] || continue
    body=$(jq -r '.body // ""' <<<"$note")
    parsed=$(printf '%s' "$body" | codec_note_parse "$max")
    entries=$(jq -c --argjson n "$note" --argjson p "$parsed" --argjson ok "$(protocol_ids_ok "$parsed")" '. + [{note: $n, parse: $p, ids_ok: $ok}]' <<<"$entries")
  done < <(jq -c '.notes | map(select(.system != true)) | sort_by(.id) | .[]' <<<"$discussion")
  printf '%s\n' "$entries"
}

protocol_change_ids() {
  jq -r '(.intent_changes // [])[] | ((.remove_owns // [])[], (.add_owns // [])[], (.remove_uses // [])[], ((.add_uses // [])[] | .resource), ((.add_agreed // [])[] | .resource))' 2>/dev/null
}

protocol_split_id() {
  local re='^([^ ]+) / (endpoints|tables|events|routes|types) / (.+)$'
  [[ $1 =~ $re ]] || return 1
  PROTOCOL_ID_SERVICE=${BASH_REMATCH[1]}
  PROTOCOL_ID_TYPE=${BASH_REMATCH[2]}
  PROTOCOL_ID_TEXT=${BASH_REMATCH[3]}
}

protocol_ids_ok() {
  local parsed=$1 id norm
  if [[ $(jq -r '.ok == true and (.doc.intent_changes != null)' <<<"$parsed") != true ]]; then
    printf 'true\n'
    return 0
  fi
  while IFS= read -r id; do
    [[ -n $id ]] || continue
    protocol_split_id "$id" || {
      printf 'false\n'
      return 0
    }
    norm=$(compare_resource_id "$PROTOCOL_ID_SERVICE" "$PROTOCOL_ID_TYPE" "$PROTOCOL_ID_TEXT") || {
      printf 'false\n'
      return 0
    }
    if [[ $norm != "$id" ]]; then
      printf 'false\n'
      return 0
    fi
  done < <(jq '.doc' <<<"$parsed" | protocol_change_ids)
  printf 'true\n'
}

protocol_normalize_changes() {
  local content=$1 id norm map='{}'
  if [[ $(jq -r '.intent_changes != null' <<<"$content") != true ]]; then
    printf '%s\n' "$content"
    return 0
  fi
  while IFS= read -r id; do
    [[ -n $id ]] || continue
    protocol_split_id "$id" || return 2
    norm=$(compare_resource_id "$PROTOCOL_ID_SERVICE" "$PROTOCOL_ID_TYPE" "$PROTOCOL_ID_TEXT") || return 2
    map=$(jq -c --arg o "$id" --arg n "$norm" '. + {($o): $n}' <<<"$map")
  done < <(protocol_change_ids <<<"$content")
  jq -c --argjson m "$map" '
    .intent_changes |= (if type == "array" then map(
      (if .remove_owns then .remove_owns |= map($m[.] // .) else . end)
      | (if .add_owns then .add_owns |= map($m[.] // .) else . end)
      | (if .remove_uses then .remove_uses |= map($m[.] // .) else . end)
      | (if .add_uses then .add_uses |= map(.resource |= ($m[.] // .)) else . end)
      | (if .add_agreed then .add_agreed |= map(.resource |= ($m[.] // .)) else . end)) else . end)' <<<"$content"
}

protocol_ops_map() {
  local pairs=$1 context=$2 ref=$3 pair id changes side record ops status all map='{}'
  while IFS= read -r pair; do
    [[ -n $pair ]] || continue
    id=$(jq -r '.id' <<<"$pair")
    changes=$(jq -c '.changes' <<<"$pair")
    all=true
    for side in early late; do
      record=$(jq -c --arg s "$side" '.[$s]' <<<"$context")
      [[ $record != null ]] || continue
      ops=$(intent_ops_for "$changes" "$(jq -r '.ref' <<<"$record")")
      status=$(intent_ops_status "$record" "$ops" "$ref" "$id")
      if [[ $(jq -r 'all(.[]; .status == "done")' <<<"$status") != true ]]; then
        all=false
      fi
    done
    map=$(jq -c --arg k "$id" --argjson v "$all" '. + {($k): $v}' <<<"$map")
  done < <(jq -c '.[]' <<<"$pairs")
  printf '%s\n' "$map"
}

protocol_entry_pairs() {
  jq -c '[.[] | select(.parse.ok == true and (.parse.doc.intent_changes != null) and ((.parse.marker == "decross:proposal") or (.parse.marker == "decross:decision"))) | {id: (.note.id | tostring), changes: .parse.doc.intent_changes}]' <<<"$1"
}

protocol_discussion_ref() {
  jq -r --arg d "$2" '"\(.early.ref // "?") / \($d)"' <<<"$1"
}

protocol_note_edited() {
  jq -e 'has("last_edited_by")' >/dev/null <<<"$1" || return 2
  jq -e '.last_edited_by != null' >/dev/null <<<"$1"
}

protocol_valid_at() {
  [[ $(protocol_jq "$(protocol_prog valid_at)" --arg did "" --argjson p "$1" --arg t "$2" --argjson ctx "$3") == true ]]
}

protocol_replay() {
  local discussion=$1 context=$2 entries pairs ops did out rc ref
  did=$(jq -r '.id // ""' <<<"$discussion")
  entries=$(protocol_parse_entries "$discussion" "$context")
  if [[ $(jq 'length' <<<"$entries") -eq 0 ]]; then
    return 2
  fi
  pairs=$(protocol_entry_pairs "$entries")
  ref=$(jq -r --arg d "$did" '"\(.early.ref // "?") / \($d)"' <<<"$context")
  ops=$(protocol_ops_map "$pairs" "$context" "$ref")
  out=$(protocol_jq "$(protocol_prog replay)" --arg did "$did" --argjson entries "$entries" --argjson ctx "$context" --argjson ops "$ops" --argjson maxc "$(protocol_max_counters "$context")" 2>&1)
  rc=$?
  if (( rc != 0 )); then
    case $out in
      *missing_last_edited_by*) return 3 ;;
      *first_note_invalid*) return 2 ;;
      *) dx_log error "protocol_replay: $out"; return 2 ;;
    esac
  fi
  printf '%s\n' "$out"
}

protocol_validate_note() {
  local note=$1 thread=$2 context=$3 body parsed entry ops pairs ref did out rc
  [[ -n $thread ]] || thread=null
  body=$(jq -r '.body // ""' <<<"$note")
  parsed=$(printf '%s' "$body" | codec_note_parse "$(protocol_max_bytes "$context")")
  entry=$(jq -nc --argjson n "$note" --argjson p "$parsed" --argjson ok "$(protocol_ids_ok "$parsed")" '{note: $n, parse: $p, ids_ok: $ok}')
  did=$(jq -r '.discussion_id // ""' <<<"$thread")
  ops='{}'
  if [[ $thread != null && $(jq -r '.proposal != null and (.proposal.intent_changes != null)' <<<"$thread") == true ]]; then
    pairs=$(jq -c '[{id: (.proposal_note_id | tostring), changes: .proposal.intent_changes}]' <<<"$thread")
    ref=$(protocol_discussion_ref "$context" "$did")
    ops=$(protocol_ops_map "$pairs" "$context" "$ref")
  fi
  out=$(protocol_jq "$(protocol_prog validate)" --arg did "$did" --argjson e "$entry" --argjson th "$thread" --argjson ctx "$context" --argjson ops "$ops" --argjson maxc "$(protocol_max_counters "$context")" 2>&1)
  rc=$?
  if (( rc != 0 )); then
    case $out in
      *missing_last_edited_by*) return 3 ;;
      *) dx_log error "protocol_validate_note: $out"; return 2 ;;
    esac
  fi
  printf '%s\n' "$out"
}

protocol_find_thread() {
  local discussions=$1 conflict_id=$2 early=$3 late=$4 context=$5 discussion thread rc
  local candidates='[]' closed='[]'
  while IFS= read -r discussion; do
    [[ -n $discussion ]] || continue
    thread=$(protocol_replay "$discussion" "$context")
    rc=$?
    if (( rc == 3 )); then
      return 3
    fi
    (( rc == 0 )) || continue
    if ! jq -e --arg k "$conflict_id" --argjson e "$early" --argjson l "$late" \
      '.conflict_id == $k and .early.project_id == $e.project_id and .early.iid == $e.iid and .late.project_id == $l.project_id and .late.iid == $l.iid' >/dev/null <<<"$thread"; then
      continue
    fi
    if [[ $(jq -r '.state' <<<"$thread") == closed ]]; then
      closed=$(jq -c --argjson t "$thread" '. + [$t.discussion_id]' <<<"$closed")
    else
      candidates=$(jq -c --argjson t "$thread" '. + [$t]' <<<"$candidates")
    fi
  done < <(jq -c '.[] | select(.individual_note != true)' <<<"$discussions")
  jq -nc --argjson c "$candidates" --argjson cl "$closed" '
    ($c | sort_by(.first_note_id)) as $s
    | {thread: ($s[0] // null), closed: $cl, ignored: ($s[1:] | map(.discussion_id))}'
}

protocol_notify_ok() {
  local notes=$1 conflict_id=$2 thread_ref=$3 context=$4 max
  max=$(protocol_max_bytes "$context")
  local entries='[]' note parsed
  while IFS= read -r note; do
    [[ -n $note ]] || continue
    parsed=$(jq -r '.body // ""' <<<"$note" | codec_note_parse "$max")
    entries=$(jq -c --argjson n "$note" --argjson p "$parsed" '. + [{note: $n, parse: $p}]' <<<"$entries")
  done < <(jq -c '.[] | select(.system != true)' <<<"$notes")
  protocol_jq "$(protocol_prog notify_ok)" --arg did "" --argjson e "$entries" --arg k "$conflict_id" --argjson t "$thread_ref" --argjson ctx "$context" >/dev/null 2>&1 && return 0
  return 1
}

protocol_pending() {
  local thread=$1 side=$2 ops=$3 config=$4
  jq -rn --argjson th "$thread" --arg side "$side" --argjson ops "$ops" --argjson cfg "$config" '
    ($cfg.max_counter_rounds // 2) as $maxc
    | if $th == null then "wait"
      else
        ($side | if . == "early" then "late" else "early" end) as $o
        | $th.state as $s
        | if $s == "open" then (if $th.ready[$side] then "wait" else "choose" end)
          elif $s == "negotiating" then (if $side == "early" then "propose" else "wait" end)
          elif $s == "proposed" then (if $side == "late" then "reply" else "wait" end)
          elif $s == "countered" then (if $side == "early" then "propose" else "wait" end)
          elif $s == "accepted" then (if $th.decisions[$side] == null then "confirm" else "wait" end)
          elif $s == "escalated" then "settle"
          elif $s == "manual_proposed" then (if $th.decisions[$side] == null then "confirm" else "wait" end)
          elif $s == "decided" then (if all($ops[]; .status == "done") then "none" else "apply_decision" end)
          else "none" end
      end'
}

protocol_may_close() {
  local thread=$1 contested=$2 ops_early=$3 ops_late=$4 meta=$5 found_at=$6
  jq -en --argjson th "$thread" --argjson c "$contested" --argjson oe "$ops_early" --argjson ol "$ops_late" --argjson m "$meta" --arg f "$found_at" '
    def norm: if test("\\.[0-9]+Z$") then sub("\\.(?<x>[0-9]+)Z$"; "." + ((.x + "000")[0:3]) + "Z") else sub("Z$"; ".000Z") end;
    ($m.complete == true and ($m.started_at | norm) > ($f | norm))
    and (if $th == null then ($c | length) == 0 else (($c | length) == 0 or (($c | sort | unique) != ($th.resources | sort | unique))) end)
    and ($th == null or $th.state != "decided" or (all($oe[]; .status == "done") and all($ol[]; .status == "done")))' >/dev/null
}

protocol_build() {
  local type=$1 content=$2 thread=$3 sender=$4 context=$5 doc marker round body parsed entry side out rc now max id
  now=$(dx_now)
  content=$(protocol_normalize_changes "$content") || {
    dx_log error "protocol_build: invalid resource id in intent_changes"
    return 2
  }
  if [[ $type == accept || $type == counter || ( $type == decision && $(jq -r 'has("resolution")' <<<"$content") == false ) ]]; then
    if [[ $(jq -r '.proposal_note_id == null' <<<"$thread") == true ]]; then
      printf 'invalid_transition\n' >&2
      return 3
    fi
  fi
  if ! doc=$(jq -cn --arg t "$type" --argjson c "$content" --argjson th "$thread" --argjson s "$sender" --argjson ctx "$context" '
    def based: [$ctx.early, $ctx.late] | map({feature: .ref, intent_note_id: .note_id, updated_at: .updated_at});
    def only($keys): with_entries(select(.key as $k | $keys | index($k)));
    {protocol_version: 1, conflict_id: $th.conflict_id, sender: $s}
    + (if $t == "ready" then {}
       elif $t == "proposal" then {round: ($th.round + 1), based_on: based, conflict: $th.resources} + ($c | only(["intent_changes", "strategy", "contract", "order"]))
       elif $t == "counter" then {round: $th.round, in_reply_to: $th.proposal_note_id} + ($c | only(["reason", "alternative"]))
       elif $t == "accept" then {in_reply_to: $th.proposal_note_id}
       elif $t == "decision" then
         (if $c.resolution != null then {based_on: based, conflict: $th.resources} + ($c | only(["resolution", "intent_changes"]))
          else {in_reply_to: $th.proposal_note_id} end)
       elif $t == "escalate" then ($c | only(["reason", "details", "in_reply_to"]))
       elif $t == "closed" then {reason: "resolved"}
       else error("unknown type") end)' 2>/dev/null); then
    dx_log error "protocol_build: cannot build $type"
    return 2
  fi
  marker="decross:$type"
  round=$(jq -r '.round // empty' <<<"$doc")
  [[ $type == proposal || $type == counter ]] && marker="$marker round=$round"
  body=$(jq -c '.' <<<"$doc" | codec_note_build "$marker") || return 2
  max=$(protocol_max_bytes "$context")
  parsed=$(printf '%s' "$body" | codec_note_parse "$max")
  side=$(jq -nr --argjson th "$thread" --argjson s "$sender" 'if $s.project_id == $th.early.project_id and $s.iid == $th.early.iid then "early" elif $s.project_id == $th.late.project_id and $s.iid == $th.late.iid then "late" else "none" end')
  [[ $side != none ]] || return 3
  id=$(jq -r '([.messages[].note_id] | max) + 1' <<<"$thread")
  entry=$(jq -nc --argjson p "$parsed" --argjson id "$id" --arg at "$now" --argjson author "$(jq -c --arg s "$side" '.[$s].author // {id: null}' <<<"$context")" \
    '{note: {id: $id, created_at: $at, author: $author, last_edited_by: null, system: false}, parse: $p}')
  local pairs ops ref
  ops='{}'
  if [[ $(jq -r '.proposal != null and (.proposal.intent_changes != null)' <<<"$thread") == true ]]; then
    pairs=$(jq -c '[{id: (.proposal_note_id | tostring), changes: .proposal.intent_changes}]' <<<"$thread")
    ref=$(protocol_discussion_ref "$context" "$(jq -r '.discussion_id' <<<"$thread")")
    ops=$(protocol_ops_map "$pairs" "$context" "$ref")
  fi
  out=$(protocol_jq "$(protocol_prog validate)" --arg did "$(jq -r '.discussion_id' <<<"$thread")" --argjson e "$entry" --argjson th "$thread" --argjson ctx "$context" --argjson ops "$ops" --argjson maxc "$(protocol_max_counters "$context")" 2>&1)
  rc=$?
  if (( rc != 0 )); then
    dx_log error "protocol_build: $out"
    return 3
  fi
  if [[ $(jq -r '.valid' <<<"$out") != true ]]; then
    printf '%s\n' "$(jq -r '.reason' <<<"$out")" >&2
    case $(jq -r '.reason' <<<"$out") in
      invalid_schema) return 2 ;;
      *) return 3 ;;
    esac
  fi
  if [[ $type == accept || ( $type == decision && $(jq -r 'has("resolution")' <<<"$doc") == false ) ]]; then
    if [[ $(protocol_jq "$(protocol_prog valid_now)" --arg did "" --argjson p "$(jq -c '.proposal' <<<"$thread")" --argjson ctx "$context") != true ]]; then
      printf 'stale_based_on\n' >&2
      return 3
    fi
  fi
  printf '%s\n' "$doc"
}
