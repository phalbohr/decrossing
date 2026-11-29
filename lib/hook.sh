hook_jesc() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\t'/\\t}
  s=${s//$'\r'/\\r}
  printf '%s' "$s"
}

hook_deny_json() {
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$(hook_jesc "$1")"
}

hook_warn_json() {
  printf '{"systemMessage":"%s"}\n' "$(hook_jesc "$1")"
}

hook_deny() {
  HOOK_DENIED=1
  if [[ ${HOOK_MODE:-deny} == warn ]]; then
    hook_warn_json "decrossing (warn mode) would deny: $1"
  else
    hook_deny_json "$1"
  fi
}

hook_log() {
  local home sid=${1:-unknown}
  home=${DECROSSING_HOME:-$HOME/.decrossing}
  mkdir -p "$home/log" 2>/dev/null || return 0
  printf '%s hook %s\n' "$(dx_now 2>/dev/null)" "$2" >> "$home/log/$sid.log" 2>/dev/null || true
}

hook_internal_error() {
  local sid=$1 message=$2
  hook_log "$sid" "internal error: $message"
  hook_deny_json "decrossing: internal error ($message); run decrossing status; to stop decrossing for this session the user runs \"decrossing config set paused true\" in a terminal or with ! in the prompt"
}

hook_home() {
  printf '%s\n' "${DECROSSING_HOME:-$HOME/.decrossing}"
}

hook_normpath() {
  local path=$1 part
  local -a out=()
  local IFS=/
  for part in $path; do
    case $part in
      ''|.) ;;
      ..) (( ${#out[@]} > 0 )) && unset 'out[${#out[@]}-1]' ;;
      *) out+=("$part") ;;
    esac
  done
  printf '/%s\n' "${out[*]}"
}

hook_abs() {
  local base=$1 path=$2
  case $path in
    /*) hook_normpath "$path" ;;
    \~|\~/*) hook_normpath "$HOME${path#\~}" ;;
    *) hook_normpath "$base/$path" ;;
  esac
}

hook_under() {
  local path=$1 dir=$2
  dir=${dir%/}
  [[ $path == "$dir" || $path == "$dir"/* ]]
}

hook_existing_dir() {
  local path=$1
  while [[ -n $path && $path != / && ! -d $path ]]; do
    path=${path%/*}
    [[ -n $path ]] || path=/
  done
  printf '%s\n' "${path:-/}"
}

declare -gA HOOK_BRANCH_CACHE=()
HOOK_REPO=

hook_resolve() {
  local dir out
  dir=$(hook_existing_dir "$1")
  HOOK_REPO=
  if out=$(git -C "$dir" rev-parse --show-toplevel --abbrev-ref HEAD 2>/dev/null); then
    HOOK_REPO=${out%%$'\n'*}
    HOOK_BRANCH_CACHE[$HOOK_REPO]=${out#*$'\n'}
    [[ ${HOOK_BRANCH_CACHE[$HOOK_REPO]} != HEAD ]] || HOOK_BRANCH_CACHE[$HOOK_REPO]=
    return 0
  fi
  if out=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null); then
    HOOK_REPO=$out
    HOOK_BRANCH_CACHE[$HOOK_REPO]=$(git -C "$out" symbolic-ref --short HEAD 2>/dev/null || true)
    return 0
  fi
  return 1
}

hook_branch_of() {
  if [[ -n ${HOOK_BRANCH_CACHE[$1]+x} ]]; then
    printf '%s\n' "${HOOK_BRANCH_CACHE[$1]}"
  else
    git -C "$1" symbolic-ref --short HEAD 2>/dev/null || true
  fi
}

hook_input_fields() {
  local input=$1
  eval "$(jq -r '@sh "HOOK_SID=\(.session_id // "") HOOK_CWD=\(.cwd // "") HOOK_TOOL=\(.tool_name // "") HOOK_FILE=\(.tool_input.file_path // .tool_input.notebook_path // "") HOOK_CMD=\(.tool_input.command // "")"' <<<"$input")"
}

HOOK_SEG_TEXT=()
HOOK_SEG_COMPLEX=()

hook_push_seg() {
  local text=$1 complex=$2
  text=${text#"${text%%[![:space:]]*}"}
  text=${text%"${text##*[![:space:]]}"}
  [[ -n $text ]] || return 0
  HOOK_SEG_TEXT+=("$text")
  HOOK_SEG_COMPLEX+=("$complex")
}

hook_split() {
  local s=$1 i c n=${#1} cur='' q='' complex=0 prev='' next paren=0 hd_delim='' hd_dash=0 hd_quoted=0
  HOOK_SEG_TEXT=()
  HOOK_SEG_COMPLEX=()
  for (( i = 0; i < n; i++ )); do
    c=${s:i:1}
    if [[ -n $q ]]; then
      cur+=$c
      if [[ $q == '"' && $c == "\\" ]]; then
        i=$((i + 1))
        cur+=${s:i:1}
      elif [[ $c == "$q" ]]; then
        q=''
      elif [[ $q == '"' && $c == '$' && ${s:i+1:1} == '(' ]]; then
        complex=1
      elif [[ $c == '`' ]]; then
        complex=1
      fi
      prev=$c
      continue
    fi
    next=${s:i+1:1}
    case $c in
      "'"|'"') q=$c; cur+=$c ;;
      \\)
        cur+=$c
        i=$((i + 1))
        cur+=${s:i:1}
        ;;
      '`') complex=1; cur+=$c ;;
      '$')
        cur+=$c
        if [[ $next == '(' ]]; then
          complex=1
        fi
        ;;
      '<'|'>')
        if [[ $c == '<' && $next == '<' && ${s:i+2:1} != '<' ]]; then
          local j=$((i + 2)) dq='' delim=''
          hd_dash=0
          hd_quoted=0
          if [[ ${s:j:1} == '-' ]]; then
            hd_dash=1
            j=$((j + 1))
          fi
          while [[ ${s:j:1} == ' ' || ${s:j:1} == $'\t' ]]; do
            j=$((j + 1))
          done
          if [[ ${s:j:1} == "'" || ${s:j:1} == '"' ]]; then
            dq=${s:j:1}
            hd_quoted=1
            j=$((j + 1))
            while (( j < n )) && [[ ${s:j:1} != "$dq" ]]; do
              delim+=${s:j:1}
              j=$((j + 1))
            done
            j=$((j + 1))
          else
            while (( j < n )); do
              case ${s:j:1} in
                ' '|$'\t'|$'\n'|';'|'&'|'|'|'<'|'>'|')') break ;;
              esac
              delim+=${s:j:1}
              j=$((j + 1))
            done
          fi
          cur+=${s:i:j-i}
          i=$((j - 1))
          hd_delim=$delim
          prev=${s:i:1}
          continue
        fi
        cur+=$c
        if [[ $next == '(' ]]; then
          complex=1
        fi
        ;;
      '(')
        if [[ $prev == '$' || $prev == '<' || $prev == '>' ]]; then
          paren=$((paren + 1))
          cur+=$c
        else
          hook_push_seg "$cur" "$complex"
          cur=''
          complex=0
        fi
        ;;
      ')')
        if (( paren > 0 )); then
          paren=$((paren - 1))
          cur+=$c
        else
          hook_push_seg "$cur" "$complex"
          cur=''
          complex=0
        fi
        ;;
      '&')
        if [[ $next == '&' ]]; then
          hook_push_seg "$cur" "$complex"
          cur=''
          complex=0
          i=$((i + 1))
        elif [[ $prev == '>' || $next == '>' ]]; then
          cur+=$c
        else
          hook_push_seg "$cur" "$complex"
          cur=''
          complex=0
        fi
        ;;
      '|')
        if [[ $prev == '>' ]]; then
          cur+=$c
        else
          if [[ $next == '|' || $next == '&' ]]; then
            i=$((i + 1))
          fi
          hook_push_seg "$cur" "$complex"
          cur=''
          complex=0
        fi
        ;;
      ';'|$'\n')
        if [[ $c == $'\n' && -n $hd_delim ]]; then
          local k=$((i + 1)) line cmp body=''
          while (( k < n )); do
            line=${s:k}
            line=${line%%$'\n'*}
            cmp=$line
            if (( hd_dash )); then
              cmp=${line#"${line%%[!$'\t']*}"}
            fi
            k=$((k + ${#line} + 1))
            [[ $cmp == "$hd_delim" ]] && break
            body+=$line$'\n'
          done
          if (( ! hd_quoted )) && [[ $body == *'$('* || $body == *'`'* ]]; then
            complex=1
          fi
          hook_push_seg "$cur" "$complex"
          cur=''
          complex=0
          hd_delim=''
          i=$((k - 1))
        else
          hook_push_seg "$cur" "$complex"
          cur=''
          complex=0
        fi
        ;;
      *) cur+=$c ;;
    esac
    prev=$c
  done
  hook_push_seg "$cur" "$complex"
}

HOOK_TOK=()
HOOK_OP=()

hook_tokens() {
  local s=$1 i c n=${#1} cur='' q='' have=0 next pre op
  HOOK_TOK=()
  HOOK_OP=()
  for (( i = 0; i < n; i++ )); do
    c=${s:i:1}
    if [[ -n $q ]]; then
      if [[ $c == "$q" ]]; then
        q=''
      elif [[ $q == '"' && $c == "\\" ]]; then
        i=$((i + 1))
        cur+=${s:i:1}
      else
        cur+=$c
      fi
      continue
    fi
    case $c in
      "'"|'"') q=$c; have=1 ;;
      \\)
        i=$((i + 1))
        cur+=${s:i:1}
        have=1
        ;;
      ' '|$'\t')
        if (( have )); then
          HOOK_TOK+=("$cur")
          HOOK_OP+=(0)
          cur=''
          have=0
        fi
        ;;
      '>')
        pre=$cur
        if [[ $have == 1 && ( $pre =~ ^[0-9]*$ || $pre == '&' ) ]]; then
          op=$pre'>'
        else
          if (( have )); then
            HOOK_TOK+=("$cur")
            HOOK_OP+=(0)
          fi
          op='>'
        fi
        next=${s:i+1:1}
        if [[ $next == '>' || $next == '|' ]]; then
          op+=$next
          i=$((i + 1))
        fi
        HOOK_TOK+=("$op")
        HOOK_OP+=(1)
        cur=''
        have=0
        ;;
      *) cur+=$c; have=1 ;;
    esac
  done
  if (( have )); then
    HOOK_TOK+=("$cur")
    HOOK_OP+=(0)
  fi
}

hook_strip_prefix() {
  local seg=$1 re='^(env[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)+'
  if [[ $seg =~ $re ]]; then
    seg=${seg:${#BASH_REMATCH[0]}}
  elif [[ $seg =~ ^env[[:space:]]+ ]]; then
    seg=${seg:${#BASH_REMATCH[0]}}
  fi
  printf '%s\n' "$seg"
}

hook_is_literal() {
  local v=$1
  [[ $v == \~ || $v == \~/* ]] && v=${v#\~}
  [[ $v != *'$'* && $v != *'`'* && $v != *'*'* && $v != *'?'* && $v != *'['* && $v != *'{'* && $v != *'~'* ]]
}

HOOK_WRITE_TARGETS=()
HOOK_WRITE_CMD=0
HOOK_WRITE_UNKNOWN=0

hook_segment_writes() {
  local seg=$1 i tok target cmdword start=0 j sub formatpatch=0
  local -a words=()
  HOOK_WRITE_TARGETS=()
  HOOK_WRITE_CMD=0
  HOOK_WRITE_UNKNOWN=0
  hook_tokens "$seg"
  for (( i = 0; i < ${#HOOK_TOK[@]}; i++ )); do
    if (( HOOK_OP[i] )) && [[ ${HOOK_TOK[i]} =~ ^([0-9]*|&)(>>|>\||>)$ ]]; then
      target=${HOOK_TOK[i+1]:-}
      case $target in
        /dev/null|/dev/stdout|/dev/stderr|'&'[0-9]*|'&-') ;;
        *) [[ -n $target ]] && HOOK_WRITE_TARGETS+=("$target") ;;
      esac
      i=$((i + 1))
    elif (( ! HOOK_OP[i] )); then
      words+=("${HOOK_TOK[i]}")
    fi
  done
  while (( start < ${#words[@]} )); do
    tok=${words[start]}
    if [[ $tok =~ ^[A-Za-z_][A-Za-z0-9_]*= || $tok == env ]]; then
      start=$((start + 1))
    else
      break
    fi
  done
  cmdword=${words[start]:-}
  if [[ ( $cmdword == *'$'* || $cmdword == *'`'* ) && $cmdword != '${CLAUDE_PLUGIN_ROOT}/bin/decrossing' && $cmdword != '$CLAUDE_PLUGIN_ROOT/bin/decrossing' ]]; then
    HOOK_WRITE_UNKNOWN=1
  fi
  cmdword=${cmdword##*/}
  local -a args=("${words[@]:start+1}")
  local noopt=()
  for tok in "${args[@]}"; do
    [[ $tok == -* ]] || noopt+=("$tok")
  done
  case $cmdword in
    tee|cp|mv|install|touch|truncate|rm|patch)
      HOOK_WRITE_CMD=1
      HOOK_WRITE_TARGETS+=("${noopt[@]}")
      for tok in "${args[@]}"; do
        [[ $tok == --target-directory=* ]] && HOOK_WRITE_TARGETS+=("${tok#--target-directory=}")
      done
      ;;
    dd)
      HOOK_WRITE_CMD=1
      for tok in "${args[@]}"; do
        [[ $tok == of=* ]] && HOOK_WRITE_TARGETS+=("${tok#of=}")
      done
      ;;
    ln|rsync)
      HOOK_WRITE_CMD=1
      HOOK_WRITE_TARGETS+=("${noopt[@]}")
      for tok in "${args[@]}"; do
        [[ $tok == --target-directory=* ]] && HOOK_WRITE_TARGETS+=("${tok#--target-directory=}")
      done
      ;;
    xargs)
      HOOK_WRITE_CMD=1
      HOOK_WRITE_UNKNOWN=1
      ;;
    sed)
      for tok in "${args[@]}"; do
        if [[ $tok == -i* || $tok == --in-place* ]]; then
          HOOK_WRITE_CMD=1
        fi
      done
      (( HOOK_WRITE_CMD )) && HOOK_WRITE_TARGETS+=("${noopt[@]}")
      ;;
    perl)
      local inplace=0 eflag=0
      for tok in "${args[@]}"; do
        [[ $tok =~ ^-[a-zA-Z]*i ]] && inplace=1
        [[ $tok == -e || $tok == -E || $tok =~ ^-[a-zA-Z]*e ]] && eflag=1
      done
      if (( inplace )); then
        HOOK_WRITE_CMD=1
        HOOK_WRITE_TARGETS+=("${noopt[@]}")
      elif (( eflag )); then
        HOOK_WRITE_UNKNOWN=1
      fi
      ;;
    git)
      for tok in "${args[@]}"; do
        [[ $tok == format-patch ]] && formatpatch=1
      done
      for (( j = 0; j < ${#args[@]}; j++ )); do
        sub=${args[j]}
        case $sub in
          --output=*) HOOK_WRITE_CMD=1; HOOK_WRITE_TARGETS+=("${sub#--output=}") ;;
          --output) HOOK_WRITE_CMD=1; HOOK_WRITE_TARGETS+=("${args[j+1]:-}"); j=$((j + 1)) ;;
          -o) [[ $formatpatch == 1 ]] && { HOOK_WRITE_CMD=1; HOOK_WRITE_TARGETS+=("${args[j+1]:-}"); } ;;
          format-patch) formatpatch=1 ;;
        esac
      done
      ;;
    python|python[0-9]*|node|ruby|awk|gawk|lua|php|eval|source|.|bash|sh|zsh|dash|ksh)
      HOOK_WRITE_UNKNOWN=1
      ;;
  esac
}

HOOK_ALLOW_EXTRA='[]'

hook_plain_decrossing() {
  local seg=$1 cmd real want re_plain
  re_plain='^"?(\$\{?CLAUDE_PLUGIN_ROOT\}?/bin/decrossing|decrossing)"?([[:space:]]|$)'
  [[ $seg =~ $re_plain ]] && return 0
  hook_tokens "$seg"
  cmd=${HOOK_TOK[0]:-}
  [[ $cmd == /* && ${cmd##*/} == decrossing && -n ${CLAUDE_PLUGIN_ROOT:-} ]] || return 1
  real=$(hook_realpath "$cmd")
  want=$(hook_realpath "$CLAUDE_PLUGIN_ROOT/bin/decrossing")
  [[ $real == "$want" ]]
}

hook_decrossing_call() {
  local seg=$1 i=0 tok assigned=0 wrapped=0 cmd
  local -a w=()
  hook_tokens "$seg"
  w=("${HOOK_TOK[@]}")
  HOOK_CALL_KIND=none
  while (( i < ${#w[@]} )); do
    tok=${w[i]}
    if [[ $tok =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
      assigned=1
    elif [[ $tok == env || $tok == command || $tok == exec || $tok == nohup || $tok == builtin || $tok == sudo || $tok == time ]]; then
      wrapped=1
    elif [[ $wrapped == 1 && $tok == -* ]]; then
      :
    else
      break
    fi
    i=$((i + 1))
  done
  cmd=${w[i]:-}
  [[ ${cmd##*/} == decrossing || $cmd == *CLAUDE_PLUGIN_ROOT*/bin/decrossing* ]] || return 1
  HOOK_CALL_KIND=call
  if (( assigned || wrapped )) || [[ ${w[i+1]:-} == watcher ]] || ! hook_plain_decrossing "${seg#"${seg%%[![:space:]]*}"}"; then
    HOOK_CALL_KIND=protected
  fi
  return 0
}

hook_defines_decrossing() {
  local re='(^|[;&|(){[:space:]])(function[[:space:]]+decrossing|decrossing[[:space:]]*\(\)|alias[[:space:]]+decrossing=|hash[[:space:]]+-p[[:space:]]+[^;&|]*decrossing)'
  [[ $1 =~ $re ]]
}

hook_env_tamper() {
  local seg=$1 re_name='(^|[[:space:]])(export|declare|typeset|unset|readonly|local)?[[:space:]]*(-[a-zA-Z]+[[:space:]]+)?(PATH|BASH_ENV|ENV|CLAUDE_PLUGIN_ROOT|DECROSSING_[A-Z_]*)(=|[[:space:]]|$)'
  local re_def='^(function[[:space:]]+decrossing|decrossing[[:space:]]*\(\)|alias[[:space:]]+decrossing=|hash[[:space:]]+-p[[:space:]]+.*decrossing)'
  [[ $seg =~ $re_def ]] && return 0
  [[ $seg =~ ^(export|declare|typeset|unset|readonly|local)([[:space:]]|$) ]] && [[ $seg =~ $re_name ]] && return 0
  local first=${seg%%[[:space:]]*}
  [[ $first =~ ^(PATH|BASH_ENV|ENV|CLAUDE_PLUGIN_ROOT|DECROSSING_[A-Z_]*)= ]] && [[ $seg != *' '* || $seg =~ ^[A-Za-z_]+=[^[:space:]]*$ ]] && return 0
  return 1
}

hook_allowed_always() {
  local seg=$1 s re_git re_branch re_dir extra
  s=$(hook_strip_prefix "$seg")
  re_git='^git( -C [^[:space:]]+)?( --no-pager)? (status|diff|log|show)([[:space:]]|$)'
  re_branch='^git( -C [^[:space:]]+)? branch([[:space:]]+(-a|-r|-v|-vv|--list|--show-current|--contains|--merged|--no-merged)([[:space:]]|$).*)?$'
  re_dir='^(cd|pushd|popd)([[:space:]]|$)'
  if hook_decrossing_call "$seg"; then
    [[ $HOOK_CALL_KIND == call ]] && return 0
    return 1
  fi
  [[ $s =~ $re_git || $s =~ $re_branch || $s =~ $re_dir ]] && return 0
  if [[ $HOOK_ALLOW_EXTRA != '[]' ]]; then
    while IFS= read -r extra; do
      [[ -n $extra ]] || continue
      dx_regex_test "$extra" "$s" && return 0
    done < <(jq -r '.[]' <<<"$HOOK_ALLOW_EXTRA")
  fi
  return 1
}

hook_is_push() {
  local s re_push re_mr re_api
  s=$(hook_strip_prefix "$1")
  re_push='^git( -C [^[:space:]]+)?( -c [^[:space:]]+)* push([[:space:]]|$)'
  re_mr='^glab( -R [^[:space:]]+)? mr (create|new)([[:space:]]|$)'
  re_api='^glab api([[:space:]]|$)'
  [[ $s =~ $re_push || $s =~ $re_mr ]] && return 0
  local tok seen_git=0 seen_glab=0 seen_mr=0
  hook_tokens "$s"
  for tok in "${HOOK_TOK[@]}"; do
    case ${tok##*/} in
      git) seen_git=1 ;;
      glab) seen_glab=1 ;;
      push) (( seen_git )) && return 0 ;;
      mr) (( seen_glab )) && seen_mr=1 ;;
      create|new) (( seen_mr )) && return 0 ;;
    esac
  done
  if [[ $s =~ $re_api && $s == *merge_requests* ]]; then
    [[ $s == *'-X POST'* || $s == *'--method POST'* || $s == *' -f '* || $s == *' -F '* || $s == *'--input'* ]] && return 0
  fi
  return 1
}

hook_mentions_push() {
  [[ $1 == *'git push'* || $1 == *'glab mr create'* || $1 == *'glab mr new'* || $1 == *'merge_requests'* ]]
}

hook_is_pause_change() {
  local seg=$1 i tok val
  local -a words=()
  hook_tokens "$seg"
  for (( i = 0; i < ${#HOOK_TOK[@]}; i++ )); do
    words+=("${HOOK_TOK[i]}")
  done
  local n=${#words[@]} k
  for (( i = 0; i + 1 < n; i++ )); do
    if [[ ${words[i]} == config && ${words[i+1]} == set ]]; then
      k=$((i + 2))
      while (( k < n )); do
        tok=${words[k]}
        case $tok in
          --session) k=$((k + 2)) ;;
          -*) k=$((k + 1)) ;;
          *) break ;;
        esac
      done
      if (( k < n )) && [[ ${words[k]} == paused ]]; then
        val=${words[k+1]:-}
        [[ $val != false ]] && return 0
      fi
    fi
  done
  local re='config[[:space:]]+set([[:space:]]+--[a-z-]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+paused[[:space:]]+["'\'']?([^[:space:]"'\'']+)'
  if [[ $seg =~ $re ]]; then
    [[ ${BASH_REMATCH[3]} != false ]] && return 0
  fi
  return 1
}

HOOK_TOUCH=

hook_touches_home() {
  local t=$1 abs=$2 real root rroot team rteam
  HOOK_TOUCH=
  if [[ $t == *CLAUDE_PLUGIN_ROOT* || $t == *DECROSSING_TEAM_CONFIG* ]]; then
    HOOK_TOUCH=plugin
    return 0
  fi
  if [[ $t == *'.decrossing/'* || $t == *'.decrossing' || $t == *DECROSSING_* ]]; then
    HOOK_TOUCH=home
    return 0
  fi
  [[ -n $abs ]] || return 1
  real=$(hook_realpath "$abs")
  if hook_under "$abs" "$(hook_home)" || hook_under "$real" "$(hook_realpath "$(hook_home)")"; then
    HOOK_TOUCH=home
    return 0
  fi
  root=${CLAUDE_PLUGIN_ROOT:-}
  if [[ -n $root ]]; then
    rroot=$(hook_realpath "$root")
    if hook_under "$abs" "$root" || hook_under "$real" "$rroot"; then
      HOOK_TOUCH=plugin
      return 0
    fi
  fi
  team=${DECROSSING_TEAM_CONFIG:-}
  if [[ -n $team ]]; then
    rteam=$(hook_realpath "$team")
    if [[ $abs == "$team" || $real == "$rteam" ]]; then
      HOOK_TOUCH=plugin
      return 0
    fi
  fi
  return 1
}

hook_deny_touch() {
  if [[ $HOOK_TOUCH == plugin ]]; then
    hook_deny "$HOOK_REASON_PLUGIN"
  else
    hook_deny "$HOOK_REASON_FILES"
  fi
}

hook_realpath() {
  local p=$1 d tail='' r
  d=$p
  while [[ ! -e $d && $d != / && -n $d ]]; do
    tail="/${d##*/}$tail"
    d=${d%/*}
  done
  [[ -n $d ]] || d=/
  if [[ ! -d $d ]]; then
    tail="/${d##*/}$tail"
    d=${d%/*}
    [[ -n $d ]] || d=/
  fi
  r=$(cd -P "$d" 2>/dev/null && pwd -P) || r=$d
  printf '%s%s\n' "${r%/}" "$tail"
}

HOOK_REASON_PAUSE='decrossing: only the user can pause decrossing; the user runs "decrossing config set paused true" in a terminal or with ! in the prompt'
HOOK_REASON_FILES='decrossing: decrossing files change only through decrossing commands'
HOOK_REASON_PLUGIN='decrossing: decrossing plugin files are protected; to work on decrossing, the user pauses it with "decrossing config set paused true" in a terminal'
HOOK_REASON_RUN='decrossing: run decrossing as "decrossing <command>" with no path, variable assignment or env, and never start the watcher from the Bash tool; the user runs such commands in a terminal'

hook_branch_switch() {
  local seg=$1 dir=$2 s re repo target
  s=$(hook_strip_prefix "$seg")
  re='^git( -C ([^[:space:]]+))? (switch( -c| -C| --create)?|checkout( -b| -B)?) ([^-[:space:]][^[:space:]]*)$'
  [[ $s =~ $re ]] || return 1
  target=${BASH_REMATCH[6]}
  repo=${BASH_REMATCH[2]:-$dir}
  if [[ $s == git*checkout* && $s != *' -b '* && $s != *' -B '* ]]; then
    git -C "$repo" show-ref --verify --quiet "refs/heads/$target" 2>/dev/null || {
      local remote found=1
      while IFS= read -r remote; do
        if git -C "$repo" show-ref --verify --quiet "refs/remotes/$remote/$target" 2>/dev/null; then
          found=0
        fi
      done < <(git -C "$repo" remote 2>/dev/null)
      (( found == 0 )) || return 1
    }
    [[ -e $repo/$target ]] && return 1
  fi
  return 0
}

hook_epoch_now() {
  jq -rn --arg t "$(dx_now)" '$t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601'
}

hook_config() {
  HOOK_CFG=$(config_load "$1" 2>/dev/null) || return 1
}

hook_cfg_get() {
  jq -r "$1" <<<"$HOOK_CFG"
}

hook_jq_state() {
  cat <<'JQ'
def ts: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
def pairline: "\(.mine.id) (\(.mine.relation)) x \(.theirs.id) (\(.theirs.relation))";
def conflict_line($c):
  "decrossing: conflict with \($c.with_ref // "unknown") (\($c.with_author // "unknown"), branch \($c.with_branch // "unknown")\(if $c.with_mrs_merged == true then ", MRs merged" else "" end)): "
  + (if ($c.entries // []) | length > 0 then ($c.entries | map(pairline) | join("; ")) else (($c.resources // []) | join("; ")) end)
  + "; next step: \($c.pending // "wait"); details: decrossing conflicts show \($c.conflict_id)";
def blocks($c; $service): ($c.blocked_services // []) as $b | ($b | index("*")) != null or ($service != null and ($b | index($service)) != null);
def result($code; $key; $reasons): [$code, ($key // ""), ($reasons | join("\u001e"))] | join("\u001f");
. as $s
| ($s.repos // [] | map(select(.path == $r and .branch == $b)) | .[0]) as $repo
| if $repo == null then result("fallback"; null; [])
  elif $repo.branch_iid == null then result("silent"; null; [])
  elif $repo.in_scope == false then result("silent"; null; [])
  elif $repo.in_scope == null then result("scope_null"; null; [])
  else
    ([$s.features[]? | select((.repos // []) | index($r) != null)] | .[0]) as $f
    | if $f == null then result("fallback"; null; [])
      elif $f.intent == "missing" then result("deny"; null; ["decrossing: publish the intent first: decrossing intent publish --issue \($f.ref_hint // "<service>#<iid>")"])
      elif $f.intent == "ambiguous" then result("deny"; null; ["decrossing: two active intents match branch \($b): \(($f.ambiguous_refs // []) | join(", "))"])
      elif $f.intent == "unknown" then result("deny"; null; ["decrossing: cannot check branch \($b) offline; edits wait for GitLab"])
      elif $f.intent == "broken" then result("deny"; null; ["decrossing: own intent is invalid (\($f.broken_reason // "unknown")); fix it with decrossing intent publish"])
      elif $f.never_checked == true then result("deny"; null; ["decrossing: \($f.ref) was never checked on this computer; edits wait for the first successful full scan"])
      elif ($f.checked_intent == null) or ($f.intent_version == null) or ($f.checked_intent.note_id != $f.intent_version.note_id) or ($f.checked_intent.updated_at != $f.intent_version.updated_at) then
        result("deny"; null; ["decrossing: check of the new intent version is running"])
      else
        ([$f.conflicts[]? | select(blocks(.; $repo.service)) | conflict_line(.)]) as $lines
        | ("\($f.feature.project_id)-\($f.feature.iid)") as $key
        | if ($lines | length) > 0 then result("deny"; $key; $lines)
          elif (["stale", "offline", "no_access"] | index($s.connection.status)) != null then result("warn:\($s.connection.status)"; $key; [])
          else result("ok"; $key; []) end
    end
  end
JQ
}

hook_jq_known() {
  cat <<'JQ'
def conflict_line($c):
  "decrossing: conflict with \($c.with_ref // "unknown") (unknown, branch unknown): " + (($c.resources // []) | join("; ")) + "; next step: wait; details: decrossing conflicts show \($c.conflict_id)";
def blocks($c; $service): ($c.blocked_services // []) as $b | ($b | index("*")) != null or ($service != null and ($b | index($service)) != null);
[.publishing.pid // "", ([.conflicts[]? | select(.conflict_id as $i | ($have | index($i)) | not) | select(blocks(.; $service)) | conflict_line(.)] | join("\u001e"))] | join("\u001f")
JQ
}

HOOK_STATE_FILE=
HOOK_TOOL=
HOOK_CWD=
HOOK_SID=
HOOK_FILE=
HOOK_CMD=
HOOK_MODE=deny
HOOK_CFG=
HOOK_PAUSED=false
HOOK_EMPTY=false
HOOK_PUSH_CHECK=true
HOOK_PATTERN='^(?:[\w-]+/)?(\d+)-'
HOOK_MAX_AGE=30
HOOK_MIN_INTERVAL=10

hook_apply_cfg() {
  local cfg=$1
  eval "$(jq -r '@sh "HOOK_PAUSED=\(.paused // false) HOOK_EMPTY=\(.scope_empty // false) HOOK_MODE=\(.hook_mode // "deny") HOOK_PUSH_CHECK=\(if .push_check == null then true else .push_check end) HOOK_PATTERN=\(.branch_pattern // "^(?:[\\w-]+/)?(\\d+)-") HOOK_MAX_AGE=\(.state_max_age_s // 30) HOOK_MIN_INTERVAL=\(.hook_fallback_min_interval_s // 10)"' <<<"$cfg")"
  HOOK_ALLOW_EXTRA=$(jq -c '.bash_allow // []' <<<"$cfg")
}

hook_config_slow() {
  local cfg
  cfg=$(config_load "$1") || return 1
  jq -c '{paused, scope_empty: ((.scope.groups | length) == 0 and (.scope.projects | length) == 0), hook_mode, push_check, branch_pattern, state_max_age_s, hook_fallback_min_interval_s, bash_allow}' <<<"$cfg"
}

hook_pick_state() {
  local sid=$1 home file out age cfg now
  home=$(hook_home)
  now=$(dx_now)
  HOOK_STATE_FILE=
  HOOK_FRESH_CFG=
  for file in "$home/state/$sid.json" "$home/state/$sid.hook.json"; do
    [[ -f $file ]] || continue
    out=$(jq -r --arg n "$now" 'def ts: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601; [((($n | ts) - (.written_at | ts)) | tostring), ((.config // null) | tojson)] | join("\u001f")' "$file" 2>/dev/null) || {
      HOOK_STATE_BAD=1
      continue
    }
    age=${out%%$'\x1f'*}
    cfg=${out#*$'\x1f'}
    if (( age <= ${HOOK_MAX_AGE:-30} )); then
      HOOK_STATE_FILE=$file
      if [[ $cfg != null ]] && ! hook_config_newer_than "$sid" "$file"; then
        HOOK_FRESH_CFG=$cfg
      fi
      return 0
    fi
  done
  return 1
}

hook_config_newer_than() {
  local sid=$1 file=$2 home team
  home=$(hook_home)
  team=${DECROSSING_TEAM_CONFIG:-${CLAUDE_PLUGIN_ROOT:-}/decrossing.yaml}
  [[ $home/sessions/$sid.yaml -nt $file || $home/config.yaml -nt $file || $team -nt $file ]]
}

hook_load_config() {
  local sid=$1 cfg
  hook_pick_state "$sid" || true
  if [[ -n $HOOK_FRESH_CFG ]]; then
    hook_apply_cfg "$HOOK_FRESH_CFG"
    hook_pick_state "$sid" || true
    return 0
  fi
  cfg=$(hook_config_slow "$sid") || return 1
  hook_apply_cfg "$cfg"
  hook_pick_state "$sid" || true
}

hook_load_checks() {
  local dir=${HOOK_LIB_DIR:-${BASH_SOURCE[0]%/*}} m
  declare -F check_once >/dev/null && return 0
  for m in gitlab scan compare intent lock protocol negotiate check; do
    source "$dir/$m.sh"
  done
}

hook_remote_path() {
  local url=$1 re_url='^[a-zA-Z][a-zA-Z0-9+.-]*://([^@/]+@)?[^/]+/(.+)$' re_scp='^[^@/]+@[^:/]+:(.+)$' out=
  if [[ $url =~ $re_url ]]; then
    out=${BASH_REMATCH[2]}
  elif [[ $url =~ $re_scp ]]; then
    out=${BASH_REMATCH[1]}
  else
    return 1
  fi
  out=${out%/}
  printf '%s\n' "${out%.git}"
}

hook_out_of_scope() {
  local repo=$1 branch=$2 remote rpath snap
  remote=$(git -C "$repo" remote get-url origin 2>/dev/null || true)
  rpath=$(hook_remote_path "$remote" 2>/dev/null || true)
  [[ -n $rpath ]] || return 0
  [[ -z $(state_known_find "$rpath" "$branch") ]] || return 1
  snap="$(hook_home)/scope.json"
  [[ -f $snap ]] || return 1
  [[ $(jq -r --arg p "$rpath" 'any(.projects[]?; .path == $p)' "$snap" 2>/dev/null) == false ]]
}

hook_fallback() {
  local sid=$1 repo=$2 home memfile last now age
  home=$(hook_home)
  memfile="$home/state/$sid.hookmem.json"
  now=$(dx_now)
  last=$(jq -r '.last_fallback_at // empty' "$memfile" 2>/dev/null || true)
  if [[ -n $last ]]; then
    age=$(( $(dx_epoch "$now") - $(dx_epoch "$last") ))
    (( age >= HOOK_MIN_INTERVAL )) || return 1
  fi
  local result
  hook_load_checks
  local crc=0
  result=$(check_once "$sid" --fresh --repo "$repo" 2>/dev/null) || crc=$?
  (( crc == 2 )) && return 2
  (( crc == 0 )) || return 1
  [[ -n $result ]] || return 1
  printf '%s\n' "$result" | dx_atomic_write "$home/state/$sid.hook.json"
  local mem
  mem=$(jq -c --arg t "$now" '(. // {}) + {last_fallback_at: $t}' "$memfile" 2>/dev/null || printf '{"last_fallback_at":"%s"}' "$now")
  printf '%s\n' "$mem" | dx_atomic_write "$memfile"
  HOOK_STATE_FILE="$home/state/$sid.hook.json"
  return 0
}

hook_warn_once() {
  local sid=$1 status=$2 memfile last
  memfile="$(hook_home)/state/$sid.hookmem.json"
  last=$(jq -r '.last_warned_status // empty' "$memfile" 2>/dev/null || true)
  [[ $last != "$status" ]] || return 1
  local mem
  mem=$(jq -c --arg s "$status" '(. // {}) + {last_warned_status: $s}' "$memfile" 2>/dev/null || printf '{"last_warned_status":"%s"}' "$status")
  printf '%s\n' "$mem" | dx_atomic_write "$memfile"
  return 0
}

hook_split_result() {
  local out=$1
  HOOK_R_CODE=${out%%$'\x1f'*}
  out=${out#*$'\x1f'}
  HOOK_R_KEY=${out%%$'\x1f'*}
  HOOK_R_REASONS=${out#*$'\x1f'}
  HOOK_R_REASONS=${HOOK_R_REASONS//$'\x1e'/$'\n'}
}

hook_check_repo() {
  local sid=$1 repo=$2 branch=$3 out home kfile known pid extra service have
  home=$(hook_home)
  if [[ -n $branch ]]; then
    dx_regex_test "$HOOK_PATTERN" "$branch" || return 0
  else
    return 0
  fi
  if [[ -n $HOOK_STATE_FILE ]]; then
    out=$(jq -r --arg r "$repo" --arg b "$branch" "$(hook_jq_state)" "$HOOK_STATE_FILE") || return 70
    hook_split_result "$out"
  else
    HOOK_R_CODE=fallback
  fi
  if [[ $HOOK_R_CODE == fallback ]]; then
    if hook_out_of_scope "$repo" "$branch"; then
      return 0
    fi
    local frc2=0
    hook_fallback "$sid" "$repo" || frc2=$?
    if (( frc2 == 2 )); then
      HOOK_REASON='decrossing: scope setup error: duplicate service names in the Scope; fix the team rules'
      return 1
    fi
    if (( frc2 == 0 )); then
      out=$(jq -r --arg r "$repo" --arg b "$branch" "$(hook_jq_state)" "$HOOK_STATE_FILE") || return 70
      hook_split_result "$out"
      if [[ $HOOK_R_CODE == fallback ]]; then
        HOOK_REASON='decrossing: feature check is running; retry in a few seconds'
        return 1
      fi
    else
      HOOK_REASON='decrossing: feature check is running; retry in a few seconds'
      return 1
    fi
  fi
  case $HOOK_R_CODE in
    silent) return 0 ;;
    scope_null)
      local remote
      remote=$(git -C "$repo" remote get-url origin 2>/dev/null || true)
      remote=$(hook_remote_path "$remote" 2>/dev/null || true)
      if [[ -n $remote && -n $(state_known_find "$remote" "$branch") ]]; then
        local key
        key=$(state_known_find "$remote" "$branch" | head -n 1)
        kfile="$home/features/$key.json"
        known=$(jq -r --arg k "$key" '.conflicts[]? | "decrossing: conflict with \(.with_ref // "unknown") (unknown, branch unknown): \((.resources // []) | join("; ")); next step: wait; details: decrossing conflicts show \(.conflict_id)"' "$kfile" 2>/dev/null || true)
        if [[ -n $known ]]; then
          HOOK_REASON=$known
          return 1
        fi
        return 0
      fi
      HOOK_REASON="decrossing: cannot check $repo offline (repository not seen online on this computer); edits wait for GitLab"
      return 1
      ;;
    deny)
      HOOK_REASON=$HOOK_R_REASONS
      return 1
      ;;
  esac
  if [[ -n $HOOK_R_KEY ]]; then
    kfile="$home/features/$HOOK_R_KEY.json"
    if [[ -f $kfile ]]; then
      service=$(jq -r --arg r "$repo" '[.repos[]? | select(.path == $r) | .service][0] // ""' "$HOOK_STATE_FILE")
      have=$(jq -c --arg r "$repo" '[.features[]? | select((.repos // []) | index($r) != null) | .conflicts[]?.conflict_id]' "$HOOK_STATE_FILE")
      out=$(jq -r --arg service "$service" --argjson have "$have" "$(hook_jq_known)" "$kfile" 2>/dev/null) || return 70
      pid=${out%%$'\x1f'*}
      extra=${out#*$'\x1f'}
      if [[ -n $pid && $pid =~ ^[0-9]+$ ]] && dx_pid_alive "$pid"; then
        HOOK_REASON='decrossing: check of the new intent version is running'
        return 1
      fi
      if [[ -n $extra ]]; then
        HOOK_REASON=${extra//$'\x1e'/$'\n'}
        return 1
      fi
    fi
  fi
  case $HOOK_R_CODE in
    warn:*)
      HOOK_WARN_STATUS=${HOOK_R_CODE#warn:}
      ;;
  esac
  return 0
}

hook_jq_push() {
  cat <<'JQ'
def pairline: "\(.mine.id) (\(.mine.relation)) x \(.theirs.id) (\(.theirs.relation))";
def conflict_line($c):
  "decrossing: conflict with \($c.with_ref // "unknown") (\($c.with_author // "unknown"), branch \($c.with_branch // "unknown")\(if $c.with_mrs_merged == true then ", MRs merged" else "" end)): "
  + (if ($c.entries // []) | length > 0 then ($c.entries | map(pairline) | join("; ")) else (($c.resources // []) | join("; ")) end)
  + "; next step: \($c.pending // "wait"); details: decrossing conflicts show \($c.conflict_id)";
def result($code; $reasons): [$code, ($reasons | join("\u001e"))] | join("\u001f");
. as $s
| ($s.repos // [] | map(select(.path == $r)) | .[0]) as $repo
| if $repo == null then result("deny"; ["decrossing: cannot find the target repository of the push; run it from the repository directory"])
  elif $repo.in_scope == false or $repo.branch_iid == null then result("silent"; [])
  elif $repo.in_scope == null then result("deny"; ["decrossing: cannot check \($r) offline (repository not seen online on this computer); push waits for GitLab"])
  else
    ([$s.features[]? | select((.repos // []) | index($r) != null)] | .[0]) as $f
    | if $s.connection.status != "online" then result("deny"; ["decrossing: GitLab unavailable (\($s.connection.status)), check not done; push waits"])
      elif $s.connection.last_full_scan_complete != true then
        result("deny"; ["decrossing: full scan incomplete (\(($s.connection.scan_errors // []) | length) errors\(if (($s.connection.broken_intents // []) | length) > 0 then ", broken intent: " + (($s.connection.broken_intents | map("\(.ref) by \((.authors // []) | join(", "))")) | join("; ")) else "" end)), push denied"])
      elif $f == null or $f.intent == "missing" then result("deny"; ["decrossing: publish the intent first: decrossing intent publish --issue \($f.ref_hint // "<service>#<iid>")"])
      elif $f.intent == "ambiguous" then result("deny"; ["decrossing: two active intents match branch \($b): \(($f.ambiguous_refs // []) | join(", "))"])
      elif $f.intent == "unknown" then result("deny"; ["decrossing: GitLab unavailable (\($s.connection.status)), check not done; push waits"])
      elif $f.intent == "broken" then result("deny"; ["decrossing: own intent is invalid (\($f.broken_reason // "unknown")); fix it with decrossing intent publish"])
      elif ($f.conflicts // []) | length > 0 then result("deny"; [$f.conflicts[] | conflict_line(.)])
      else result("silent"; []) end
  end
JQ
}

hook_push_target() {
  local seg=$1 dir=$2 s re
  s=$(hook_strip_prefix "$seg")
  re='^git -C ([^[:space:]]+)'
  HOOK_PUSH_UNKNOWN=0
  HOOK_PUSH_DIR=$dir
  if [[ $s =~ $re ]]; then
    local d=${BASH_REMATCH[1]//[\"\']/}
    if hook_is_literal "$d"; then
      HOOK_PUSH_DIR=$(hook_abs "$dir" "$d")
    else
      HOOK_PUSH_UNKNOWN=1
    fi
  fi
  re='^glab -R ([^[:space:]]+)'
  if [[ $s =~ $re ]] && ! hook_is_literal "${BASH_REMATCH[1]}"; then
    HOOK_PUSH_UNKNOWN=1
  fi
}

hook_check_push() {
  local sid=$1 repo=$2 branch=$3 result code reasons
  if [[ -n $branch ]]; then
    dx_regex_test "$HOOK_PATTERN" "$branch" || return 0
  else
    return 0
  fi
  if [[ $HOOK_PUSH_CHECK != true ]]; then
    hook_check_repo "$sid" "$repo" "$branch"
    return
  fi
  if hook_out_of_scope "$repo" "$branch"; then
    return 0
  fi
  hook_load_checks
  local crc=0
  result=$(check_once "$sid" --fresh --repo "$repo" 2>/dev/null) || crc=$?
  if (( crc == 2 )); then
    HOOK_REASON='decrossing: scope setup error: duplicate service names in the Scope; fix the team rules'
    return 1
  fi
  if (( crc != 0 )); then
    HOOK_REASON='decrossing: GitLab unavailable (unknown), check not done; push waits'
    return 1
  fi
  printf '%s\n' "$result" | dx_atomic_write "$(hook_home)/state/$sid.hook.json"
  local out
  out=$(printf '%s' "$result" | jq -r --arg r "$repo" --arg b "$branch" "$(hook_jq_push)") || return 70
  code=${out%%$'\x1f'*}
  reasons=${out#*$'\x1f'}
  if [[ $code == deny ]]; then
    HOOK_REASON=${reasons//$'\x1e'/$'\n'}
    return 1
  fi
  return 0
}

HOOK_DENY=
HOOK_WARN_STATUS=
HOOK_REASON=
HOOK_STATE_BAD=0

hook_has_features() {
  [[ -n $HOOK_STATE_FILE ]] || return 1
  [[ $(jq -r '(.features // []) | map(select(.feature != null)) | length > 0' "$HOOK_STATE_FILE" 2>/dev/null) == true ]]
}

hook_finish_repo() {
  local sid=$1 repo=$2 rc=0 branch
  branch=${HOOK_BRANCH_CACHE[$repo]-}
  HOOK_REASON=
  hook_check_repo "$sid" "$repo" "$branch" || rc=$?
  if (( rc == 70 )); then
    return 70
  fi
  if (( rc != 0 )); then
    HOOK_DENY=$HOOK_REASON
    return 1
  fi
  return 0
}

hook_decide_edit() {
  local sid=$1 cwd=$2 file=$3 abs repo frc=0
  abs=$(hook_abs "$cwd" "$file")
  if hook_touches_home "" "$abs"; then
    hook_deny_touch
    return 0
  fi
  hook_resolve "$(dirname "$abs")" || return 0
  repo=$HOOK_REPO
  hook_finish_repo "$sid" "$repo" || frc=$?
  (( frc == 70 )) && return 70
  if (( frc != 0 )); then
    hook_deny "$HOOK_DENY"
    return 0
  fi
  hook_emit_warn_if_any "$sid"
}

hook_emit_warn_if_any() {
  local sid=$1
  if [[ -n $HOOK_WARN_STATUS ]] && hook_warn_once "$sid" "$HOOK_WARN_STATUS"; then
    hook_warn_json "decrossing: GitLab $HOOK_WARN_STATUS; edits allowed, push denied until GitLab is reachable"
  fi
}

HOOK_PUSH_DENY=
HOOK_DENIED=0

hook_decide_bash() {
  local rc=0
  HOOK_PUSH_DENY=
  HOOK_DENIED=0
  hook_decide_bash_inner "$@" || rc=$?
  (( rc == 0 )) || return "$rc"
  if [[ -n $HOOK_PUSH_DENY && $HOOK_DENIED == 0 ]]; then
    hook_deny "$HOOK_PUSH_DENY"
  fi
  return 0
}

hook_cd_arg() {
  local s=$1
  hook_tokens "$s"
  HOOK_CD_KIND=
  case ${HOOK_TOK[0]:-} in
    cd|pushd) HOOK_CD_KIND="cd"; HOOK_CD_ARG=${HOOK_TOK[1]:-} ;;
    popd) HOOK_CD_KIND=popd ;;
  esac
}

hook_decide_bash_inner() {
  local sid=$1 cwd=$2 command=$3 i seg s dir unknown=0 t n
  local -a seg_dir=() seg_unknown=() seg_push=() seg_pushdir=() seg_pushunk=() seg_allowed=() seg_targets=() seg_wunk=() seg_iscd=()
  local any_push=0 all_allowed=1 target_unknown=0 any_dcall=0 any_tamper=0
  dir=$cwd
  hook_split "$command"
  n=${#HOOK_SEG_TEXT[@]}
  (( n > 0 )) || return 0
  hook_defines_decrossing "$command" && any_tamper=1
  for (( i = 0; i < n; i++ )); do
    seg=${HOOK_SEG_TEXT[i]}
    s=$(hook_strip_prefix "$seg")
    seg_dir[i]=$dir
    seg_unknown[i]=$unknown
    if hook_is_pause_change "$seg"; then
      hook_deny "$HOOK_REASON_PAUSE"
      return 0
    fi
    if hook_decrossing_call "$seg"; then
      any_dcall=1
      if [[ $HOOK_CALL_KIND == protected ]]; then
        hook_deny "$HOOK_REASON_RUN"
        return 0
      fi
    fi
    hook_env_tamper "$seg" && any_tamper=1
    hook_segment_writes "$seg"
    local joined='' writes=0 wunk=$HOOK_WRITE_UNKNOWN
    for t in "${HOOK_WRITE_TARGETS[@]}"; do
      local tabs=''
      hook_is_literal "$t" && tabs=$(hook_abs "$dir" "$t")
      if hook_touches_home "$t" "$tabs"; then
        hook_deny_touch
        return 0
      fi
      joined+=$t$'\n'
    done
    seg_targets[i]=$joined
    seg_wunk[i]=$wunk
    (( ${#HOOK_WRITE_TARGETS[@]} > 0 || HOOK_WRITE_CMD )) && writes=1
    local push=0 complex=${HOOK_SEG_COMPLEX[i]} evalish=0
    [[ $s =~ ^(eval|bash|sh|source|\.)[[:space:]] ]] && evalish=1
    if hook_is_push "$seg" || { (( complex == 1 || evalish )) && hook_mentions_push "$seg"; }; then
      push=1
      any_push=1
      hook_push_target "$seg" "$dir"
      seg_pushdir[i]=$HOOK_PUSH_DIR
      if (( unknown || HOOK_PUSH_UNKNOWN || complex == 1 || evalish )); then
        seg_pushunk[i]=1
      else
        seg_pushunk[i]=0
      fi
    fi
    seg_push[i]=$push
    hook_cd_arg "$s"
    seg_iscd[i]=0
    if [[ -n $HOOK_CD_KIND ]]; then
      seg_iscd[i]=1
    fi
    if (( ! push && ! writes && ! wunk && complex != 1 )) && hook_allowed_always "$seg"; then
      seg_allowed[i]=1
    else
      seg_allowed[i]=0
      (( push )) || all_allowed=0
    fi
    hook_cd_arg "$s"
    if [[ $HOOK_CD_KIND == cd ]]; then
      if [[ -z $HOOK_CD_ARG ]]; then
        dir=$HOME
      elif [[ $HOOK_CD_ARG != - ]] && hook_is_literal "$HOOK_CD_ARG"; then
        dir=$(hook_abs "$dir" "$HOOK_CD_ARG")
      else
        unknown=1
      fi
    elif [[ $HOOK_CD_KIND == popd ]]; then
      unknown=1
    fi
  done
  if (( any_dcall && any_tamper )); then
    hook_deny "$HOOK_REASON_RUN"
    return 0
  fi
  if (( any_push )); then
    local idx
    for (( idx = 0; idx < n; idx++ )); do
      (( seg_push[idx] )) || continue
      if (( seg_pushunk[idx] )); then
        HOOK_PUSH_DENY="decrossing: cannot find the target repository of the push; run it from the repository directory"
        break
      fi
      local prc=0
      hook_resolve "${seg_pushdir[idx]}" || continue
      HOOK_REASON=
      hook_check_push "$sid" "$HOOK_REPO" "${HOOK_BRANCH_CACHE[$HOOK_REPO]-}" || prc=$?
      (( prc == 70 )) && return 70
      if (( prc != 0 )); then
        HOOK_PUSH_DENY=$HOOK_REASON
        break
      fi
    done
  fi
  (( all_allowed )) && return 0
  local only_switch=1 nswitch=0
  for (( i = 0; i < n; i++ )); do
    (( seg_push[i] )) && continue
    (( seg_iscd[i] )) && continue
    if (( HOOK_SEG_COMPLEX[i] == 0 )) && hook_branch_switch "${HOOK_SEG_TEXT[i]}" "${seg_dir[i]}"; then
      nswitch=$((nswitch + 1))
    else
      only_switch=0
    fi
  done
  (( only_switch && nswitch == 1 )) && return 0
  local -a check_repos=()
  local re_g='^git -C ([^[:space:]]+)'
  for (( i = 0; i < n; i++ )); do
    (( seg_push[i] )) && continue
    (( seg_allowed[i] )) && continue
    (( seg_iscd[i] )) && continue
    seg=${HOOK_SEG_TEXT[i]}
    s=$(hook_strip_prefix "$seg")
    local evalish2=0
    [[ $s =~ ^(eval|bash|sh|source|\.)[[:space:]] ]] && evalish2=1
    if (( seg_unknown[i] || seg_wunk[i] || HOOK_SEG_COMPLEX[i] == 1 || evalish2 )); then
      target_unknown=1
      continue
    fi
    local added=0 gdir=${seg_dir[i]} tt
    while IFS= read -r tt; do
      [[ -n $tt ]] || continue
      added=1
      if hook_is_literal "$tt"; then
        local tpath
        tpath=$(hook_abs "${seg_dir[i]}" "$tt")
        [[ -d $tpath ]] || tpath=$(dirname "$tpath")
        hook_resolve "$tpath" && check_repos+=("$HOOK_REPO")
      else
        target_unknown=1
      fi
    done <<<"${seg_targets[i]}"
    if (( ! added )); then
      if [[ $s =~ $re_g ]]; then
        local gd=${BASH_REMATCH[1]//[\"\']/}
        if hook_is_literal "$gd"; then
          gdir=$(hook_abs "$gdir" "$gd")
        else
          target_unknown=1
          continue
        fi
      fi
      hook_resolve "$gdir" && check_repos+=("$HOOK_REPO")
    fi
  done
  local seen=" " repo
  for repo in "${check_repos[@]}"; do
    [[ $seen == *" $repo "* ]] && continue
    seen+="$repo "
    HOOK_DENY=
    local frc=0
    hook_finish_repo "$sid" "$repo" || frc=$?
    (( frc == 70 )) && return 70
    if (( frc != 0 )); then
      hook_deny "$HOOK_DENY"
      return 0
    fi
  done
  if (( target_unknown )) && hook_has_features; then
    hook_deny "decrossing: cannot find the target repository of this command"
    return 0
  fi
  hook_emit_warn_if_any "$sid"
}

hook_all_allowed_quick() {
  local i seg
  hook_split "$1"
  (( ${#HOOK_SEG_TEXT[@]} > 0 )) || return 1
  for (( i = 0; i < ${#HOOK_SEG_TEXT[@]}; i++ )); do
    seg=${HOOK_SEG_TEXT[i]}
    [[ ${HOOK_SEG_COMPLEX[i]} == 0 ]] || return 1
    hook_is_push "$seg" && return 1
    hook_is_pause_change "$seg" && return 1
    hook_segment_writes "$seg"
    (( ${#HOOK_WRITE_TARGETS[@]} > 0 || HOOK_WRITE_CMD || HOOK_WRITE_UNKNOWN )) && return 1
    HOOK_ALLOW_EXTRA='[]'
    hook_allowed_always "$seg" || return 1
  done
  return 0
}

hook_decide() {
  local input=$1
  hook_input_fields "$input"
  [[ -n $HOOK_SID ]] || return 70
  HOOK_STATE_BAD=0
  if ! hook_load_config "$HOOK_SID" || (( HOOK_STATE_BAD )); then
    if [[ $HOOK_TOOL == Bash ]] && hook_all_allowed_quick "$HOOK_CMD"; then
      return 0
    fi
    return 70
  fi
  [[ $HOOK_PAUSED == true || $HOOK_EMPTY == true ]] && return 0
  case $HOOK_TOOL in
    Edit|Write|MultiEdit|NotebookEdit)
      [[ -n $HOOK_FILE ]] || return 0
      hook_decide_edit "$HOOK_SID" "$HOOK_CWD" "$HOOK_FILE"
      ;;
    Bash)
      [[ -n $HOOK_CMD ]] || return 0
      hook_decide_bash "$HOOK_SID" "${HOOK_CWD:-$PWD}" "$HOOK_CMD"
      ;;
    *) return 0 ;;
  esac
}

hook_pre_tool_use() {
  local input out rc sid
  if ! command -v jq >/dev/null 2>&1; then
    hook_internal_error unknown "jq is missing"
    return 0
  fi
  input=$(cat)
  sid=$(jq -r '.session_id // "unknown"' <<<"$input" 2>/dev/null || printf 'unknown')
  out=$(set -eEo pipefail; trap 'exit 70' ERR; hook_decide "$input")
  rc=$?
  if (( rc != 0 )); then
    hook_internal_error "$sid" "hook failed with status $rc"
    return 0
  fi
  [[ -z $out ]] || printf '%s\n' "$out"
  return 0
}

hook_user_prompt_submit() {
  local input sid file now home
  input=$(cat 2>/dev/null) || return 0
  sid=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null) || return 0
  [[ -n $sid ]] || return 0
  home=$(hook_home)
  file="$home/state/$sid.json"
  [[ -f $file ]] || return 0
  now=$(dx_now)
  jq -c --arg n "$now" '
    def ts: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
    select(((($n | ts) - (.written_at | ts)) <= (.config.state_max_age_s // 30)) and (.paused != true) and ((.config.scope_empty // false) | not) and ((.notices.unread // 0) > 0))
    | {hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: "decrossing: \(.notices.unread) unread notices; run decrossing conflicts show"}}' "$file" 2>/dev/null || true
  return 0
}
