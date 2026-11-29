degraded_field() {
  local key=$1 input=$2 pattern
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$key" 'first(.. | objects | .[$k] // empty)' <<<"$input" 2>/dev/null
    return 0
  fi
  pattern='s/.*"'"$key"'"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p'
  printf '%s' "$input" | tr '\n' ' ' | sed -n -E "$pattern" | head -n 1
}

degraded_paused() {
  local sid=$1 home file
  home=${DECROSSING_HOME:-$HOME/.decrossing}
  for file in "$home/sessions/$sid.yaml" "$home/config.yaml"; do
    if [[ -f $file ]] && grep -E -q '^paused:[[:space:]]*true[[:space:]]*$' "$file"; then
      return 0
    fi
  done
  return 1
}

degraded_dir() {
  local tool=$1 file=$2 cwd=$3 dir
  case $tool in
    Edit|Write|MultiEdit|NotebookEdit)
      [[ -n $file ]] || return 1
      dir=$(dirname "$file")
      while [[ ! -d $dir && $dir != / && $dir != . ]]; do
        dir=$(dirname "$dir")
      done
      printf '%s\n' "$dir"
      ;;
    Bash)
      printf '%s\n' "$cwd"
      ;;
    *)
      return 1
      ;;
  esac
}

degraded_branch() {
  local dir=$1 branch
  [[ -n $dir && -d $dir ]] || return 1
  branch=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null) || return 1
  printf '%s\n' "$branch"
}

degraded_feature_branch() {
  local re='^([A-Za-z0-9_-]+/)?[0-9]+-'
  [[ $1 =~ $re ]]
}

degraded_files_touch() {
  local tool=$1 file=$2 cwd=$3 cmd=$4 home root nq
  home=${DECROSSING_HOME:-$HOME/.decrossing}
  root=${CLAUDE_PLUGIN_ROOT:-}
  case $tool in
    Edit|Write|MultiEdit|NotebookEdit)
      [[ -n $file ]] || return 1
      [[ $file == *"/../"* || $file == *"/./"* || $file == */.. ]] && return 0
      [[ $file == "$home/"* ]] && return 0
      [[ -n $root && $file == "$root/"* ]] && return 0
      [[ -n ${DECROSSING_TEAM_CONFIG:-} && $file == "$DECROSSING_TEAM_CONFIG" ]] && return 0
      [[ $file == *"/.decrossing/"* ]] && return 0
      ;;
    Bash)
      nq=${cmd//\"/}
      nq=${nq//\'/}
      nq=${nq//\\/}
      [[ $nq == *.decrossing* || $nq == *DECROSSING_* || $nq == *CLAUDE_PLUGIN_ROOT* ]] && return 0
      [[ -n $root && $nq == *"$root"* ]] && return 0
      [[ $nq == *"$home"* ]] && return 0
      [[ " $nq " =~ [^A-Za-z0-9_]paused[^A-Za-z0-9_] ]] && return 0
      case $nq in
        *[*?[]*) [[ $nq == *.dec* || $nq == *paus* || $nq == *DECROSSING* ]] && return 0 ;;
      esac
      [[ $cwd == "$home" || $cwd == "$home/"* ]] && return 0
      [[ -n $root && ($cwd == "$root" || $cwd == "$root/"*) ]] && return 0
      ;;
  esac
  return 1
}

degraded_command_allowed() {
  local cmd=$1 read_re switch_re nl cr bs
  nl=$'\n'
  cr=$'\r'
  bs=\\
  [[ $cmd == *"$nl"* || $cmd == *"$cr"* || $cmd == *"$bs"* ]] && return 1
  read_re='^git (status|diff|log|show)( [^;&|<>$`]*)?$'
  switch_re='^git switch [^-;&|<>$`][^ ;&|<>$`]*$'
  if [[ $cmd =~ $read_re && $cmd != *--output* ]]; then
    return 0
  fi
  [[ $cmd =~ $switch_re ]]
}

degraded_pre_tool_use() {
  local cause=$1 input tool file cwd sid cmd dir branch safe
  input=$(cat)
  tool=$(degraded_field tool_name "$input")
  file=$(degraded_field file_path "$input")
  [[ -n $file ]] || file=$(degraded_field notebook_path "$input")
  cwd=$(degraded_field cwd "$input")
  sid=$(degraded_field session_id "$input")
  cmd=$(degraded_field command "$input"; printf .)
  cmd=${cmd%.}
  cmd=${cmd%$'\n'}
  if degraded_files_touch "$tool" "$file" "$cwd" "$cmd"; then
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"decrossing: reduced mode (%s); decrossing files change only through decrossing commands"}}\n' "$cause"
    return 0
  fi
  degraded_paused "$sid" && return 0
  dir=$(degraded_dir "$tool" "$file" "$cwd") || return 0
  branch=$(degraded_branch "$dir") || return 0
  degraded_feature_branch "$branch" || return 0
  if [[ $tool == Bash ]] && degraded_command_allowed "$cmd"; then
    return 0
  fi
  safe=$(printf '%s' "$branch" | tr -d '\042\134')
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"decrossing: reduced mode (%s); edits on feature branch %s are blocked; the user installs the missing tool, or pauses decrossing in a terminal"}}\n' "$cause" "$safe"
}

degraded_session_start() {
  local cause=$1 tool=$2
  printf '{"systemMessage":"decrossing: reduced mode (%s; install it with brew install %s). Edits on feature branches are blocked until decrossing runs fully."}\n' "$cause" "$tool"
}

degraded_run() {
  local cause=$1 tool=$2 cmd=${3:-} sub=${4:-}
  case $cmd:$sub in
    hook:session-start) degraded_session_start "$cause" "$tool" ;;
    hook:pre-tool-use) degraded_pre_tool_use "$cause" ;;
    hook:user-prompt-submit|hook:session-end) return 0 ;;
    *)
      printf 'decrossing: reduced mode (%s); install it with brew install %s\n' "$cause" "$tool" >&2
      return 7
      ;;
  esac
}
