_intent_defs() {
  cat <<'JQ'
def types: ["endpoints", "tables", "events", "routes", "types"];
def is_type: . as $k | types | any(. == $k);
def top: ["schema_version", "status", "branch", "services", "agreed"];
def strs: type == "array" and all(.[]; type == "string");
def uses_ok: type == "array" and all(.[]; type == "object" and ((keys - ["resource", "used_by"]) == []) and (.resource | type == "string") and (if has("used_by") then (.used_by | strs) else true end));
def type_ok: type == "object" and ((keys | length) > 0) and all(keys[]; . == "owns" or . == "uses") and (if has("owns") then (.owns | strs) else true end) and (if has("uses") then (.uses | uses_ok) else true end);
def services_ok: type == "object" and all(.[]; type == "object" and all(to_entries[]; (.key | is_type) and (.value | type_ok)));
def agreed_ok: type == "array" and all(.[]; type == "object" and ((keys | sort) == ["consumer", "discussion", "owner", "proposal_note_id", "resource"]) and (.proposal_note_id | type == "number") and all([.resource, .owner, .consumer, .discussion][]; type == "string"));
JQ
}

_intent_apply_program() {
  cat <<'JQ'
def entry($rel; $row; $ub): ($row.resource | split(" / ")) as $p | {id: $row.resource, service: $p[0], type: $p[1], relation: $rel, used_by: $ub, text: ($p[2:] | join(" / "))};
. as $doc
| reduce range(0; $rows | length) as $i ({e: $e, a: ($doc.agreed // [])};
    ($rows[$i]) as $row
    | if $st[$i].status != "apply" then .
      elif $row.op == "remove_owns" then .e |= map(select(((.relation == "owns") and (.id == $row.resource)) | not))
      elif $row.op == "remove_uses" then .e |= map(select(((.relation == "uses") and (.id == $row.resource)) | not))
      elif $row.op == "add_owns" then .e += [entry("owns"; $row; null)]
      elif $row.op == "add_uses" then .e += [entry("uses"; $row; $row.used_by)]
      else .a += [{resource: $row.resource, owner: $row.owner, consumer: $row.consumer, discussion: $d, proposal_note_id: $p}]
      end)
| . as $r
| $doc
| .services = (reduce $r.e[] as $x ({};
    setpath([$x.service, $x.type, $x.relation];
      (getpath([$x.service, $x.type, $x.relation]) // []) + [if $x.relation == "owns" then $x.text else ({resource: $x.text} + (if $x.used_by == null then {} else {used_by: $x.used_by} end)) end])))
| .agreed = $r.a
JQ
}

_intent_entries() {
  local doc=$1 rt=$2 entries row s t x id
  entries='[]'
  while IFS= read -r row; do
    s=$(jq -r '.service' <<<"$row")
    t=$(jq -r '.type' <<<"$row")
    x=$(jq -r '.text' <<<"$row")
    id=$(compare_resource_id "$s" "$t" "$x") || return 2
    entries=$(jq -c --arg id "$id" --argjson r "$row" '. + [{id: $id} + $r]' <<<"$entries")
  done < <(jq -c --argjson rt "$rt" '
    .services | to_entries[] | .key as $s
    | .value | to_entries[] | .key as $t | select($rt | any(. == $t))
    | .value | to_entries[] | .key as $rel | .value[]
    | (if type == "object" then {text: .resource, used_by: (.used_by // null)} else {text: ., used_by: null} end)
    | {service: $s, type: $t, relation: $rel, used_by: .used_by, text: .text}
  ' <<<"$doc")
  printf '%s\n' "$entries"
}

intent_validate() {
  local doc=$1 config=$2 pattern reason
  pattern=$(jq -r '.branch_pattern' <<<"$config") || return 2
  reason=$(jq -r --arg p "$pattern" "$(_intent_defs)"'
    if type != "object" then "invalid_schema"
    elif .schema_version != 1 then "unknown_schema"
    elif ((keys - top) != []) then "invalid_schema"
    elif (.status | IN("active", "released") | not) then "invalid_schema"
    elif (.branch | type) != "string" then "invalid_schema"
    elif (.branch | test($p) | not) then "invalid_schema"
    elif (.services | services_ok | not) then "invalid_schema"
    elif ((.services | length) == 0) and (.status != "released") then "invalid_schema"
    elif (has("agreed") and ((.agreed | agreed_ok) | not)) then "invalid_schema"
    else empty end
  ' <<<"$doc") || reason=invalid_schema
  if [[ -n $reason ]]; then
    printf '%s\n' "$reason" >&2
    return 2
  fi
}

intent_record() {
  local feature=$1 ref=$2 note=$3 doc=$4 config=$5 rt entries
  intent_validate "$doc" "$config" || return 2
  rt=$(jq -c '.resource_types' <<<"$config") || return 2
  entries=$(_intent_entries "$doc" "$rt") || return 2
  jq -nc --argjson f "$feature" --arg ref "$ref" --argjson n "$note" --argjson d "$doc" --argjson e "$entries" '{
    feature: $f, ref: $ref, issue_state: "opened", note_id: $n.id, author: $n.author,
    created_at: $n.created_at, updated_at: $n.updated_at, status: $d.status, branch: $d.branch,
    entries: $e, agreed: ($d.agreed // []), doc: $d}'
}

intent_find_active() {
  local active count
  active=$(jq -c '[.[] | select(.status == "active")]' <<<"$1") || return 2
  count=$(jq 'length' <<<"$active")
  case $count in
    0) return 1 ;;
    1) jq -c '.[0]' <<<"$active" ;;
    *) return 6 ;;
  esac
}

intent_by_branch() {
  jq -c --arg b "$2" '[.[] | select(.status == "active" and .branch == $b)]' <<<"$1"
}

intent_build() {
  local input=$1 branch=$2
  jq -e '(.services | type) == "object" and (.services | length) > 0' >/dev/null <<<"$input" || return 2
  jq -c --arg b "$branch" '{schema_version: 1, status: "active", branch: $b, services: .services, agreed: (.agreed // [])}' <<<"$input"
}

intent_release_doc() {
  jq -c '.status = "released"' <<<"$1"
}

intent_ops_for() {
  jq -c --arg r "$2" '[.[] | select(.feature == $r)] | .[0] // {}' <<<"$1"
}

_intent_op_rows() {
  jq -c '[
    ((.remove_owns // [])[] | {op: "remove_owns", resource: .}),
    ((.add_owns // [])[] | {op: "add_owns", resource: .}),
    ((.remove_uses // [])[] | {op: "remove_uses", resource: .}),
    ((.add_uses // [])[] | {op: "add_uses", resource: .resource, used_by: (.used_by // null)}),
    ((.add_agreed // [])[] | {op: "add_agreed", resource: .resource, owner: .owner, consumer: .consumer})
  ]' <<<"$1"
}

_intent_entry_present() {
  jq -e --arg r "$2" --arg i "$3" 'any(.entries[]; .relation == $r and .id == $i)' >/dev/null <<<"$1"
}

_intent_entry_present_used_by() {
  jq -e --arg i "$2" --argjson u "$3" 'any(.entries[]; .relation == "uses" and .id == $i and .used_by == $u)' >/dev/null <<<"$1"
}

_intent_entry_overlap() {
  local id
  while IFS= read -r id; do
    if compare_ids_overlap "$id" "$3"; then
      return 0
    fi
  done < <(jq -r --arg r "$2" '.entries[] | select(.relation == $r) | .id' <<<"$1")
  return 1
}

_intent_agreed_other() {
  jq -e --arg i "$2" --arg d "$3" 'any(.agreed[]; .resource == $i and .discussion != $d)' >/dev/null <<<"$1"
}

_intent_agreed_same() {
  jq -e --arg r "$2" --arg o "$3" --arg c "$4" --arg d "$5" --argjson p "$6" 'any(.agreed[]; .resource == $r and .owner == $o and .consumer == $c and .discussion == $d and .proposal_note_id == $p)' >/dev/null <<<"$1"
}

_intent_agreed_triple() {
  jq -e --arg r "$2" --arg o "$3" --arg c "$4" 'any(.agreed[]; .resource == $r and .owner == $o and .consumer == $c)' >/dev/null <<<"$1"
}

_intent_op_state() {
  local record=$1 row=$2 disc=$3 pn=$4 op res rel used owner consumer
  op=$(jq -r '.op' <<<"$row")
  res=$(jq -r '.resource' <<<"$row")
  case $op in
    remove_owns | remove_uses)
      rel=${op#remove_}
      if _intent_agreed_other "$record" "$res" "$disc"; then
        printf 'conflict\n'
      elif _intent_entry_present "$record" "$rel" "$res"; then
        printf 'apply\n'
      elif _intent_entry_overlap "$record" "$rel" "$res"; then
        printf 'conflict\n'
      else
        printf 'done\n'
      fi
      ;;
    add_owns)
      if _intent_entry_present "$record" owns "$res"; then
        printf 'done\n'
      elif _intent_entry_present "$record" uses "$res"; then
        printf 'conflict\n'
      else
        printf 'apply\n'
      fi
      ;;
    add_uses)
      used=$(jq -c '.used_by // null' <<<"$row")
      if _intent_entry_present_used_by "$record" "$res" "$used"; then
        printf 'done\n'
      elif _intent_entry_present "$record" owns "$res" || _intent_entry_present "$record" uses "$res"; then
        printf 'conflict\n'
      else
        printf 'apply\n'
      fi
      ;;
    add_agreed)
      owner=$(jq -r '.owner' <<<"$row")
      consumer=$(jq -r '.consumer' <<<"$row")
      if _intent_agreed_same "$record" "$res" "$owner" "$consumer" "$disc" "$pn"; then
        printf 'done\n'
      elif _intent_agreed_triple "$record" "$res" "$owner" "$consumer"; then
        printf 'conflict\n'
      else
        printf 'apply\n'
      fi
      ;;
  esac
}

intent_ops_status() {
  local record=$1 ops=$2 disc=$3 pn=$4 rows out row st all entries
  if [[ $record == null ]] || [[ $(jq -r '.status' <<<"$record") == released ]]; then
    printf '[]\n'
    return 0
  fi
  all='["endpoints","tables","events","routes","types"]'
  entries=$(_intent_entries "$(jq -c '.doc' <<<"$record")" "$all") || return 2
  record=$(jq -c --argjson e "$entries" '.entries = $e' <<<"$record") || return 2
  rows=$(_intent_op_rows "$ops") || return 2
  out='[]'
  while IFS= read -r row; do
    st=$(_intent_op_state "$record" "$row" "$disc" "$pn") || return 2
    out=$(jq -c --argjson r "$row" --arg s "$st" '. + [{op: $r.op, resource: $r.resource, status: $s}]' <<<"$out")
  done < <(jq -c '.[]' <<<"$rows")
  printf '%s\n' "$out"
}

intent_ops_apply() {
  local doc=$1 ops=$2 disc=$3 pn=$4 all entries record statuses rows
  all='["endpoints","tables","events","routes","types"]'
  entries=$(_intent_entries "$doc" "$all") || return 2
  record=$(jq -nc --argjson d "$doc" --argjson e "$entries" '{status: $d.status, entries: $e, agreed: ($d.agreed // []), doc: $d}') || return 2
  statuses=$(intent_ops_status "$record" "$ops" "$disc" "$pn") || return 2
  if jq -e 'any(.[]; .status == "conflict")' >/dev/null <<<"$statuses"; then
    return 3
  fi
  rows=$(_intent_op_rows "$ops") || return 2
  jq -c --argjson e "$entries" --argjson rows "$rows" --argjson st "$statuses" --arg d "$disc" --argjson p "$pn" "$(_intent_apply_program)" <<<"$doc"
}
