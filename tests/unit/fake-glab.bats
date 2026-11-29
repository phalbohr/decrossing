load '../helpers/common'

setup() {
  decrossing_setup
  seed_test_task
}

glab() {
  "$DECROSSING_GLAB" "$@"
}

@test "fake glab rejects a subcommand other than api" {
  run glab mr list
  [ "$status" -eq 1 ]
  [[ $output == *unsupported* ]]
}

@test "fake glab GET user returns the current user" {
  run glab api user
  [ "$status" -eq 0 ]
  [ "$(jq -r .username <<<"$output")" = "dev-a" ]
}

@test "fake glab FAKE_GLAB_USER overrides the current user per call" {
  run env FAKE_GLAB_USER=78 "$DECROSSING_GLAB" api user
  [ "$(jq -r .username <<<"$output")" = "dev-b" ]
}

@test "fake glab finds a project by URL-encoded path" {
  run glab api "projects/sandbox%2Fservices%2Fuser-service"
  [ "$status" -eq 0 ]
  [ "$(jq -r .id <<<"$output")" = "101" ]
}

@test "fake glab finds a project by a previous path" {
  fl_project 106 sandbox/services/old-name sandbox/services/renamed
  run glab api "projects/sandbox%2Fservices%2Frenamed"
  [ "$status" -eq 0 ]
  [ "$(jq -r .id <<<"$output")" = "106" ]
}

@test "fake glab answers 404 for an unknown project" {
  run glab api projects/999
  [ "$status" -eq 1 ]
  [[ $output == *"HTTP 404"* ]]
}

@test "fake glab lists group projects with pagination" {
  run glab api "groups/sandbox%2Fservices/projects?per_page=2&page=2"
  [ "$status" -eq 0 ]
  [ "$(jq 'length' <<<"$output")" = "1" ]
  [ "$(jq -r '.[0].id' <<<"$output")" = "103" ]
}

@test "fake glab filters issues by state" {
  fl_issue_update 101 2 '.state = "closed"'
  run glab api "projects/101/issues?state=opened&per_page=100"
  [ "$(jq -c 'map(.iid)' <<<"$output")" = "[1,3]" ]
}

@test "fake glab hides a confidential issue from other users" {
  fl_issue_update 101 3 '.confidential = true'
  run env FAKE_GLAB_USER=78 "$DECROSSING_GLAB" api "projects/101/issues?per_page=100"
  [ "$(jq -c 'map(.iid)' <<<"$output")" = "[1,2]" ]
  run env FAKE_GLAB_USER=78 "$DECROSSING_GLAB" api "projects/101/issues/3"
  [ "$status" -eq 1 ]
  run glab api "projects/101/issues/3"
  [ "$(jq -r .iid <<<"$output")" = "3" ]
}

@test "fake glab creates a plain note and returns it" {
  printf 'Contract proposal' > "$BATS_TEST_TMPDIR/body.md"
  run fl_note 101 1 "$BATS_TEST_TMPDIR/body.md"
  [ "$status" -eq 0 ]
  [ "$(jq -r .body <<<"$output")" = "Contract proposal" ]
  run glab api "projects/101/issues/1/notes?sort=asc&order_by=created_at"
  [ "$(jq 'length' <<<"$output")" = "1" ]
}

@test "fake glab stamps created_at from the fake clock and advances it one second per write" {
  printf 'one' > "$BATS_TEST_TMPDIR/body.md"
  run fl_note 101 1 "$BATS_TEST_TMPDIR/body.md"
  [ "$(jq -r .created_at <<<"$output")" = "2026-11-27T10:00:01.000Z" ]
  run fl_note 101 1 "$BATS_TEST_TMPDIR/body.md"
  [ "$(jq -r .created_at <<<"$output")" = "2026-11-27T10:00:02.000Z" ]
}

@test "fake glab sorts notes descending on request" {
  printf 'first' > "$BATS_TEST_TMPDIR/a.md"
  printf 'second' > "$BATS_TEST_TMPDIR/b.md"
  fl_note 101 1 "$BATS_TEST_TMPDIR/a.md" >/dev/null
  fl_note 101 1 "$BATS_TEST_TMPDIR/b.md" >/dev/null
  run glab api "projects/101/issues/1/notes?sort=desc&order_by=created_at"
  [ "$(jq -r '.[0].body' <<<"$output")" = "second" ]
}

@test "fake glab adds a reply to a discussion" {
  printf 'thread' > "$BATS_TEST_TMPDIR/a.md"
  printf 'reply' > "$BATS_TEST_TMPDIR/b.md"
  local did
  did=$(fl_discussion 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  run fl_reply 101 1 "$did" "$BATS_TEST_TMPDIR/b.md"
  [ "$status" -eq 0 ]
  run glab api "projects/101/issues/1/discussions/$did"
  [ "$(jq '.notes | length' <<<"$output")" = "2" ]
}

@test "fake glab refuses an edit of a note by another user" {
  printf 'mine' > "$BATS_TEST_TMPDIR/a.md"
  printf 'changed' > "$BATS_TEST_TMPDIR/b.md"
  local nid
  nid=$(fl_note 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  run fl_edit_note 101 1 "$nid" "$BATS_TEST_TMPDIR/b.md" 78
  [ "$status" -eq 1 ]
  [[ $output == *"HTTP 403"* ]]
}

@test "fake glab lets the author edit a note and sets updated_at" {
  printf 'mine' > "$BATS_TEST_TMPDIR/a.md"
  printf 'changed' > "$BATS_TEST_TMPDIR/b.md"
  local nid
  nid=$(fl_note 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  run fl_edit_note 101 1 "$nid" "$BATS_TEST_TMPDIR/b.md"
  [ "$status" -eq 0 ]
  [ "$(jq -r .body <<<"$output")" = "changed" ]
  [ "$(jq -r .updated_at <<<"$output")" = "2026-11-27T10:00:02.000Z" ]
}

@test "fake glab returns merge requests of a source branch" {
  printf '[{"iid":7,"source_branch":"1-change-user-roles","state":"merged"}]' > "$FAKE_GLAB_DIR/mrs/101.json"
  run glab api "projects/101/merge_requests?source_branch=1-change-user-roles&state=all"
  [ "$(jq -r '.[0].iid' <<<"$output")" = "7" ]
}

@test "fake glab injects an HTTP fault for the given count only" {
  fl_fault GET 'projects/101/issues/2$' 503 1
  run glab api projects/101/issues/2
  [ "$status" -eq 1 ]
  [[ $output == *"HTTP 503"* ]]
  run glab api projects/101/issues/2
  [ "$status" -eq 0 ]
}

@test "fake glab injects an offline fault with the network error text" {
  fl_fault GET '^user$' offline -1
  run glab api user
  [ "$status" -eq 1 ]
  [[ $output == *"no such host"* ]]
}

@test "fake glab injects a timeout as exit 124" {
  fl_fault GET '^user$' timeout 1
  run glab api user
  [ "$status" -eq 124 ]
}

@test "fake glab logs every call with its method and path" {
  glab api user >/dev/null
  glab api "projects/101/issues?state=opened" >/dev/null
  run fl_requests
  [ "${lines[0]}" = "GET user" ]
  [ "${lines[1]}" = "GET projects/101/issues?state=opened" ]
}

@test "fake glab answers unsupported for an unknown route" {
  run glab api "projects/101/unknown"
  [ "$status" -eq 1 ]
  [[ $output == *unsupported* ]]
}

@test "fake glab REST responses never show last_edited_at" {
  printf 'thread' > "$BATS_TEST_TMPDIR/a.md"
  local did
  did=$(fl_discussion 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  run glab api "projects/101/issues/1/discussions/$did"
  [ "$(jq '[.notes[] | has("last_edited_at")] | any' <<<"$output")" = "false" ]
  run glab api "projects/101/issues/1/notes"
  [ "$(jq '[.[] | has("last_edited_at")] | any' <<<"$output")" = "false" ]
}

@test "fake glab graphql returns lastEditedAt and createdAt per note alias at whole seconds, null for an unknown note" {
  printf 'thread' > "$BATS_TEST_TMPDIR/a.md"
  local nid
  nid=$(fl_note 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  run glab api graphql -f "query=query { n$nid: note(id: \"gid://gitlab/Note/$nid\") { lastEditedAt createdAt } n999999: note(id: \"gid://gitlab/Note/999999\") { lastEditedAt createdAt } }"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.data' <<<"$output")" = "{\"n$nid\":{\"lastEditedAt\":\"2026-11-27T10:00:01Z\",\"lastEditedBy\":null,\"createdAt\":\"2026-11-27T10:00:01Z\"},\"n999999\":null}" ]
}

@test "fake glab sets last_edited_at on a note edit and graphql reports it" {
  printf 'mine' > "$BATS_TEST_TMPDIR/a.md"
  printf 'changed' > "$BATS_TEST_TMPDIR/b.md"
  local nid
  nid=$(fl_note 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  fl_edit_note 101 1 "$nid" "$BATS_TEST_TMPDIR/b.md" >/dev/null
  run glab api graphql -f "query=query { n$nid: note(id: \"gid://gitlab/Note/$nid\") { lastEditedAt lastEditedBy { username } createdAt } }"
  [ "$(jq -r ".data.n$nid.lastEditedAt" <<<"$output")" = "2026-11-27T10:00:02Z" ]
  [ "$(jq -r ".data.n$nid.createdAt" <<<"$output")" = "2026-11-27T10:00:01Z" ]
  [ "$(jq -r ".data.n$nid.lastEditedBy.username" <<<"$output")" = "$(glab api user | jq -r .username)" ]
}

@test "fake glab resolve sets updated_at and last_edited_at on every note and leaves last_edited_by null" {
  printf 'thread' > "$BATS_TEST_TMPDIR/a.md"
  printf 'reply' > "$BATS_TEST_TMPDIR/b.md"
  local did nid
  did=$(fl_discussion 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  nid=$(jq -r '.[0].notes[0].id' "$FAKE_GLAB_DIR/discussions/101-1.json")
  fl_reply 101 1 "$did" "$BATS_TEST_TMPDIR/b.md" >/dev/null
  run fl_resolve 101 1 "$did"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.resolved' <<<"$output")" = "true" ]
  [ "$(jq -r '[.notes[].updated_at] | unique | join(",")' <<<"$output")" = "2026-11-27T10:00:03.000Z" ]
  run glab api graphql -f "query=query { n$nid: note(id: \"gid://gitlab/Note/$nid\") { lastEditedAt lastEditedBy { username } createdAt } }"
  [ "$(jq -r ".data.n$nid.lastEditedAt" <<<"$output")" = "2026-11-27T10:00:03Z" ]
  [ "$(jq -r ".data.n$nid.lastEditedBy" <<<"$output")" = "null" ]
  [ "$(jq -r ".data.n$nid.createdAt" <<<"$output")" = "2026-11-27T10:00:01Z" ]
}

@test "fake glab unresolve moves last_edited_at and keeps last_edited_by null" {
  printf 'thread' > "$BATS_TEST_TMPDIR/a.md"
  local did nid
  did=$(fl_discussion 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  nid=$(jq -r '.[0].notes[0].id' "$FAKE_GLAB_DIR/discussions/101-1.json")
  fl_resolve 101 1 "$did" >/dev/null
  run glab api -X PUT "projects/101/issues/1/discussions/$did?resolved=false"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.resolved' <<<"$output")" = "false" ]
  run glab api graphql -f "query=query { n$nid: note(id: \"gid://gitlab/Note/$nid\") { lastEditedAt lastEditedBy { username } } }"
  [ "$(jq -r ".data.n$nid.lastEditedAt" <<<"$output")" = "2026-11-27T10:00:03Z" ]
  [ "$(jq -r ".data.n$nid.lastEditedBy" <<<"$output")" = "null" ]
}

@test "fake glab rejects a resolve without a boolean resolved parameter" {
  printf 'thread' > "$BATS_TEST_TMPDIR/a.md"
  local did
  did=$(fl_discussion 101 1 "$BATS_TEST_TMPDIR/a.md" | jq -r .id)
  run glab api -X PUT "projects/101/issues/1/discussions/$did?resolved=maybe"
  [ "$status" -eq 1 ]
  [[ $output == *"HTTP 400"* ]]
}
