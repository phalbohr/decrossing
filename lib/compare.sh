compare_normalize() {
  local type=$1 text method name rest
  text=$(printf '%s' "${2:-}" | tr -s ' ' | sed -e 's/^ //' -e 's/ $//')
  [[ -n $text ]] || return 2
  case $type in
    endpoints)
      [[ $text == *' '* ]] || return 2
      method=${text%% *}
      printf '%s %s\n' "${method^^}" "$(_compare_path "${text#* }")"
      ;;
    routes)
      _compare_path "$text"
      ;;
    tables)
      text=${text,,}
      name=${text%%\(*}
      rest=
      if [[ $text == *\(* ]]; then
        rest="(${text#*\(}"
      fi
      printf '%s%s\n' "${name##*.}" "$rest"
      ;;
    events|types)
      printf '%s\n' "${text,,}"
      ;;
    *)
      return 2
      ;;
  esac
}

_compare_path() {
  jq -rn --arg p "$1" '
    $p
    | ascii_downcase
    | split("/")
    | map(if test("^\\{[^}]*\\}$") or test("^:[a-z_][a-z0-9_]*$") then "{}" else . end)
    | join("/")
    | if . != "/" then sub("/$"; "") else . end
  '
}

_compare_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum
  else
    shasum -a 256
  fi
}

compare_resource_id() {
  local service=$1 type=$2 norm
  norm=$(compare_normalize "$type" "${3:-}") || return 2
  printf '%s / %s / %s\n' "$service" "$type" "$norm"
}

compare_ids_overlap() {
  local a=$1 b=$2 re='^(.*)\([^()]*\)$'
  [[ $a == "$b" ]] && return 0
  if [[ $a =~ $re ]]; then
    [[ ${BASH_REMATCH[1]} == "$b" ]] && return 0
  fi
  if [[ $b =~ $re ]]; then
    [[ ${BASH_REMATCH[1]} == "$a" ]] && return 0
  fi
  return 1
}

compare_broader() {
  local a=$1 b=$2
  if [[ $a != *'('* ]]; then
    printf '%s\n' "$a"
  else
    printf '%s\n' "$b"
  fi
}

compare_early() {
  local ta tb na nb
  ta=$(dx_time_norm "$(jq -r '.created_at' <<<"$1")") || return 2
  tb=$(dx_time_norm "$(jq -r '.created_at' <<<"$2")") || return 2
  na=$(jq -r '.note_id' <<<"$1")
  nb=$(jq -r '.note_id' <<<"$2")
  if [[ $ta < $tb ]]; then
    printf 'a\n'
  elif [[ $tb < $ta ]]; then
    printf 'b\n'
  elif (( na < nb )); then
    printf 'a\n'
  else
    printf 'b\n'
  fi
}

compare_agreement() {
  jq -en --argjson a "$1" --argjson b "$2" --arg r "$3" '
    ($a.ref) as $x
    | ($b.ref) as $y
    | ([$a.agreed[]?
        | select(.resource == $r and ((.owner == $x and .consumer == $y) or (.owner == $y and .consumer == $x)))
        | {resource, owner, consumer, discussion, proposal_note_id}]) as $ea
    | ([$b.agreed[]?
        | select(.resource == $r and ((.owner == $x and .consumer == $y) or (.owner == $y and .consumer == $x)))
        | {resource, owner, consumer, discussion, proposal_note_id}]) as $eb
    | any($ea[]; . as $e | any($eb[]; . == $e))
  ' >/dev/null
}

_compare_entries() {
  jq -c --argjson t "$(jq -c .resource_types <<<"$2")" '.entries[]? | select(.type as $ty | any($t[]; . == $ty))' <<<"$1"
}

_compare_entry_overlap() {
  local a=$1 b=$2 ea=$3 eb=$4 cfg=$5 ida idb rel_a rel_b broader
  [[ $(jq -r .service <<<"$ea") == "$(jq -r .service <<<"$eb")" ]] || return 1
  [[ $(jq -r .type <<<"$ea") == "$(jq -r .type <<<"$eb")" ]] || return 1
  ida=$(jq -r .id <<<"$ea")
  idb=$(jq -r .id <<<"$eb")
  rel_a=$(jq -r .relation <<<"$ea")
  rel_b=$(jq -r .relation <<<"$eb")
  compare_ids_overlap "$ida" "$idb" || return 1
  [[ $rel_a == uses && $rel_b == uses ]] && return 1
  broader=$(compare_broader "$ida" "$idb")
  if [[ $rel_a != "$rel_b" ]]; then
    [[ $(jq -r .owns_uses_conflict <<<"$cfg") == true ]] || return 1
    compare_agreement "$a" "$b" "$broader" && return 1
  fi
  jq -nc --arg r "$broader" --arg ia "$ida" --arg ra "$rel_a" --arg ib "$idb" --arg rb "$rel_b" \
    '{resource: $r, a: {id: $ia, relation: $ra}, b: {id: $ib, relation: $rb}}'
}

compare_pair() {
  local a=$1 b=$2 cfg=$3 ka kb ea eb row rows='[]' overlap=false resources
  local early_side ef lf entries cid='' blocked_a='[]' blocked_b='[]'
  ka=$(dx_feature_key "$(jq -c .feature <<<"$a")") || return 2
  kb=$(dx_feature_key "$(jq -c .feature <<<"$b")") || return 2
  if [[ $(jq -r .status <<<"$a") == active && $(jq -r .status <<<"$b") == active ]]; then
    while IFS= read -r ea; do
      while IFS= read -r eb; do
        row=$(_compare_entry_overlap "$a" "$b" "$ea" "$eb" "$cfg") || continue
        rows=$(jq -c --argjson r "$row" '. + [$r]' <<<"$rows")
      done < <(_compare_entries "$b" "$cfg")
    done < <(_compare_entries "$a" "$cfg")
  fi
  entries=$rows
  if [[ $(jq length <<<"$entries") -gt 0 ]]; then
    overlap=true
  fi
  resources=$(jq -c '[.[].resource] | unique' <<<"$entries")
  early_side=$(compare_early "$a" "$b") || return 2
  if [[ $early_side == a ]]; then
    ef=$(jq -c .feature <<<"$a")
    lf=$(jq -c .feature <<<"$b")
  else
    ef=$(jq -c .feature <<<"$b")
    lf=$(jq -c .feature <<<"$a")
  fi
  if [[ $overlap == true ]]; then
    cid=$(compare_conflict_id "$(jq -c .feature <<<"$a")" "$(jq -c .feature <<<"$b")" "$resources")
    blocked_a=$(compare_blocked_services "$a" "$resources" "$cfg")
    blocked_b=$(compare_blocked_services "$b" "$resources" "$cfg")
  fi
  jq -nc --argjson overlap "$overlap" --argjson ef "$ef" --argjson lf "$lf" \
    --argjson resources "$resources" --argjson entries "$entries" --arg cid "$cid" \
    --arg ka "$ka" --arg kb "$kb" --argjson ba "$blocked_a" --argjson bb "$blocked_b" \
    '{overlap: $overlap, early: $ef, late: $lf, resources: $resources, entries: $entries, conflict_id: (if $overlap then $cid else null end), blocked: {($ka): $ba, ($kb): $bb}}'
}

compare_feature() {
  local feature=$1 records=$2 cfg=$3 self rec pair out='[]'
  self=$(jq -c --argjson f "$feature" '[.[] | select(.feature == $f)] | .[0] // empty' <<<"$records")
  if [[ -z $self ]]; then
    printf '[]\n'
    return 0
  fi
  while IFS= read -r rec; do
    pair=$(compare_pair "$self" "$rec" "$cfg") || return 2
    out=$(jq -c --argjson p "$pair" 'if $p.overlap then . + [$p] else . end' <<<"$out")
  done < <(jq -c --argjson f "$feature" '.[] | select(.feature != $f and .status == "active")' <<<"$records")
  printf '%s\n' "$out"
}

compare_conflict_id() {
  local ka kb line1 line2 text
  ka=$(dx_feature_key "$1") || return 2
  kb=$(dx_feature_key "$2") || return 2
  line1=$(printf '%s\n' "$ka" "$kb" | LC_ALL=C sort | paste -sd, -)
  line2=$(jq -r '.[]' <<<"$3" | LC_ALL=C sort -u)
  text="$line1"$'\n'"$line2"
  printf 'conf-%s\n' "$(printf '%s' "$text" | _compare_sha256 | cut -c1-12)"
}

compare_blocked_services() {
  local rec=$1 ids=$2 cfg=$3 matched='[]' id ent eid
  if [[ $(jq -r .block_mode <<<"$cfg") == session ]]; then
    printf '["*"]\n'
    return 0
  fi
  while IFS= read -r ent; do
    eid=$(jq -r .id <<<"$ent")
    while IFS= read -r id; do
      if compare_ids_overlap "$id" "$eid"; then
        matched=$(jq -c --argjson e "$ent" '. + [$e]' <<<"$matched")
        break
      fi
    done < <(jq -r '.[]' <<<"$ids")
  done < <(jq -c '.entries[]?' <<<"$rec")
  jq -c 'map(if .relation == "owns" then .service elif .used_by == null then "*" else .used_by[] end) | unique | if any(. == "*") then ["*"] else . end' <<<"$matched"
}
