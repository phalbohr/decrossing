load 'helpers'

bats_require_minimum_version 1.5.0

setup_file() {
  live_file_setup
}

setup() {
  live_setup
}

teardown() {
  live_teardown
}

gql() {
  "$DECROSSING_GLAB" api graphql -f "query=query { a: note(id: \"gid://gitlab/Note/$1\") { lastEditedAt createdAt lastEditedBy { username } } b: note(id: \"gid://gitlab/Note/$2\") { lastEditedAt createdAt lastEditedBy { username } } }"
}

api() {
  "$DECROSSING_GLAB" api "$@"
}

@test "RV-15 lastEditedBy is null on creation and on resolve and set only by an edit; lastEditedAt moves on resolve" {
  local pid=$(pid_of user-service) d n1 n2
  printf '{"body":"thread root"}' > "$BATS_TEST_TMPDIR/b1.json"
  printf '{"body":"reply"}' > "$BATS_TEST_TMPDIR/b2.json"
  d=$(api -X POST "projects/$pid/issues/2/discussions" --input "$BATS_TEST_TMPDIR/b1.json" -H 'Content-Type: application/json')
  n1=$(jq -r '.notes[0].id' <<<"$d")
  n2=$(api -X POST "projects/$pid/issues/2/discussions/$(jq -r .id <<<"$d")/notes" --input "$BATS_TEST_TMPDIR/b2.json" -H 'Content-Type: application/json' | jq -r .id)
  run gql "$n1" "$n2"
  [ "$(jq -r '.data | [.a.lastEditedBy, .b.lastEditedBy] | map(. == null) | all' <<<"$output")" = true ]
  [ "$(jq -r '.data | [.a.lastEditedAt == .a.createdAt, .b.lastEditedAt == .b.createdAt] | all' <<<"$output")" = true ]
  sleep 2
  api -X PUT "projects/$pid/issues/2/discussions/$(jq -r .id <<<"$d")?resolved=true" >/dev/null
  run gql "$n1" "$n2"
  [ "$(jq -r '.data | [.a.lastEditedBy, .b.lastEditedBy] | map(. == null) | all' <<<"$output")" = true ]
  [ "$(jq -r '.data.a.lastEditedAt > .data.a.createdAt' <<<"$output")" = true ]
  sleep 2
  printf '{"body":"reply edited"}' > "$BATS_TEST_TMPDIR/b3.json"
  api -X PUT "projects/$pid/issues/2/notes/$n2" --input "$BATS_TEST_TMPDIR/b3.json" -H 'Content-Type: application/json' >/dev/null
  run gql "$n1" "$n2"
  [ "$(jq -r '.data.a.lastEditedBy == null' <<<"$output")" = true ]
  [ "$(jq -r '.data.b.lastEditedBy != null' <<<"$output")" = true ]
}
