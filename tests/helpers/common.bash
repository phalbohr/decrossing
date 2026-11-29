REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

decrossing_setup() {
  export DECROSSING_HOME="$BATS_TEST_TMPDIR/home"
  export DECROSSING_TEAM_CONFIG="$BATS_TEST_TMPDIR/decrossing.yaml"
  cp "$REPO_ROOT/tests/fixtures/team.yaml" "$DECROSSING_TEAM_CONFIG"
  export DECROSSING_GLAB="$REPO_ROOT/tests/fakes/glab"
  export FAKE_GLAB_DIR="$BATS_TEST_TMPDIR/gitlab"
  export DECROSSING_INBOX=file
  export DECROSSING_TICK=0
  export DECROSSING_NOW=2026-11-27T10:00:00.000Z
  export DECROSSING_SESSION_ID=s1
  export CLAUDE_PLUGIN_ROOT="$REPO_ROOT"
  unset DECROSSING_GITLAB_HOST FAKE_GLAB_USER CLAUDE_CODE_SESSION_ID
  source "$REPO_ROOT/tests/fakes/fakelab.bash"
  source "$REPO_ROOT/tests/fixtures/seed.bash"
  fl_init
}

setup() {
  decrossing_setup
}

load_lib() {
  local module
  for module in core codec "$@"; do
    source "$REPO_ROOT/lib/$module.sh"
  done
}

make_repo() {
  local dir=$1 remote=$2 branch=$3
  git init -q "$dir"
  git -C "$dir" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m init
  git -C "$dir" checkout -q -B "$branch"
  git -C "$dir" remote add origin "https://gitlab.example/$remote.git"
}

make_umbrella() {
  local dir=$1 spec name branch src
  shift
  git init -q "$dir"
  git -C "$dir" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m init
  for spec in "$@"; do
    name=${spec%%:*}
    branch=${spec#*:}
    src="$BATS_TEST_TMPDIR/src/$name"
    if [[ ! -d $src ]]; then
      make_repo "$src" "$name" main
    fi
    git -C "$dir" -c protocol.file.allow=always submodule add -q "$src" "$name"
    git -C "$dir/$name" checkout -q -B "$branch"
  done
}

run_hook() {
  run bash -c 'printf "%s" "$1" | "$2" hook pre-tool-use' _ "$1" "$REPO_ROOT/bin/decrossing"
}

assert_denied() {
  [[ $status -eq 0 ]]
  [[ $output == *'"permissionDecision":"deny"'* ]]
  [[ $output == *"$1"* ]]
}

assert_silent() {
  [[ $status -eq 0 ]]
  [[ -z $output ]]
}

assert_warned() {
  [[ $status -eq 0 ]]
  [[ $output == *'"systemMessage"'* ]]
  [[ $output == *"$1"* ]]
}
