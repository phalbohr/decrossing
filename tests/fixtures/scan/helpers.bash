publish_intent() {
  local pid=$1 iid=$2 fixture=$3 user=${4:-77} file="$BATS_TEST_TMPDIR/intent-$pid-$iid.md"
  codec_yaml_to_json < "$REPO_ROOT/tests/fixtures/intents/$fixture.yaml" | codec_note_build intent > "$file"
  fl_note "$pid" "$iid" "$file" "$user"
}

publish_body() {
  local pid=$1 iid=$2 body=$3 user=${4:-77} file="$BATS_TEST_TMPDIR/body-$pid-$iid.md"
  printf '%s\n' "$body" > "$file"
  fl_note "$pid" "$iid" "$file" "$user"
}

publish_all_intents() {
  publish_intent 101 1 user-service-1
  publish_intent 102 1 frontend-1
  publish_intent 102 2 frontend-2
  publish_intent 102 3 frontend-3
  publish_intent 103 1 inventory-service-1
  publish_intent 103 2 inventory-service-2
  publish_intent 103 3 inventory-service-3
  publish_intent 101 2 user-service-2
}

test_config() {
  codec_yaml_to_json < "$DECROSSING_TEAM_CONFIG"
}
