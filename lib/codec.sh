CODEC_MARKER_RE='^<!-- (intent|decross:(conflict|notify|ready|proposal|counter|accept|decision|escalate|closed))( round=([1-9][0-9]*))? -->$'

codec_yaml_to_json() {
  local input parsed
  input=$(cat)
  parsed=$(yq -o=json -I0 '{"aliases": ([.. | select(kind == "alias")] | length), "doc": .}' <<<"$input" 2>/dev/null) || return 2
  jq -ce 'select(.aliases == 0 and (.doc | type == "object")) | .doc' <<<"$parsed" || return 2
}

codec_json_to_yaml() {
  yq -p=json -P '.' 2>/dev/null || return 2
}

codec_marker_parts() {
  [[ $1 =~ $CODEC_MARKER_RE ]] || return 1
  local name=${BASH_REMATCH[1]} round=${BASH_REMATCH[4]}
  case $name in
    decross:proposal|decross:counter)
      [[ -n $round ]] || return 1
      ;;
    *)
      [[ -z $round ]] || return 1
      ;;
  esac
  printf '%s %s\n' "$name" "$round"
}

codec_note_parse() {
  local max=$1 raw first parts name round size json yaml
  local fence_re='^```(yaml)?$'
  local -a lines=()
  raw=$(cat; printf x)
  raw=${raw%x}
  first=${raw%%$'\n'*}
  if [[ ! $first =~ $CODEC_MARKER_RE ]]; then
    printf '{"ok":false,"marker":null,"error":"not_decross"}\n'
    return 0
  fi
  name=${BASH_REMATCH[1]}
  if ! parts=$(codec_marker_parts "$first"); then
    jq -nc --arg m "$name" '{ok: false, marker: $m, error: "invalid_schema"}'
    return 0
  fi
  read -r name round <<<"$parts"
  size=$(printf '%s' "$raw" | LC_ALL=C wc -c | tr -d ' ')
  if (( size > max )); then
    jq -nc --arg m "$name" '{ok: false, marker: $m, error: "too_large"}'
    return 0
  fi
  mapfile -t lines < <(printf '%s' "$raw" | tail -n +2)
  if (( ${#lines[@]} > 0 )) && [[ ${lines[0]} =~ $fence_re ]]; then
    lines=("${lines[@]:1}")
  fi
  if (( ${#lines[@]} > 0 )) && [[ ${lines[-1]} == '```' ]]; then
    unset 'lines[-1]'
  fi
  yaml=$(printf '%s\n' "${lines[@]}")
  if ! json=$(codec_yaml_to_json <<<"$yaml"); then
    jq -nc --arg m "$name" '{ok: false, marker: $m, error: "invalid_yaml"}'
    return 0
  fi
  if [[ -n $round ]]; then
    jq -nc --arg m "$name" --argjson r "$round" --argjson d "$json" '{ok: true, marker: $m, round: $r, doc: $d}'
  else
    jq -nc --arg m "$name" --argjson d "$json" '{ok: true, marker: $m, doc: $d}'
  fi
}

codec_note_build() {
  local marker=$1 doc yaml
  codec_marker_parts "<!-- $marker -->" >/dev/null || return 2
  doc=$(cat)
  jq -e 'type == "object"' >/dev/null <<<"$doc" || return 2
  yaml=$(codec_json_to_yaml <<<"$doc") || return 2
  printf "<!-- %s -->\n\`\`\`yaml\n%s\n\`\`\`\n" "$marker" "$yaml"
}
