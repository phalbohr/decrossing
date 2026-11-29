load '../helpers/common'

bats_require_minimum_version 1.5.0

setup() {
  decrossing_setup
  seed_test_task
  load_lib gitlab
  export DX_REQUEST_TIMEOUT_S=5
}

bulk_notes() {
  local pid=$1 iid=$2 count=$3
  jq -nc --argjson n "$count" '[range(0; $n) | {
      id: (5000 + .), individual_note: true,
      notes: [{id: (5000 + .), body: "note \(.)", author: {id: 77, username: "dev-a", name: "Dev A"},
               created_at: (1795773600 + . | strftime("%Y-%m-%dT%H:%M:%S.000Z")),
               updated_at: (1795773600 + . | strftime("%Y-%m-%dT%H:%M:%S.000Z")),
               system: false}]}]' > "$FAKE_GLAB_DIR/discussions/$pid-$iid.json"
}

@test "error class: real glab HTTP error text" {
  [ "$(gitlab_error_class 1 'glab: 401 Unauthorized (HTTP 401)')" = 11 ]
  [ "$(gitlab_error_class 1 'glab: 404 Project Not Found (HTTP 404)')" = 12 ]
  [ "$(gitlab_error_class 1 'glab: 403 Forbidden (HTTP 403)')" = 12 ]
  [ "$(gitlab_error_class 1 'glab: 429 Too Many Requests (HTTP 429)')" = 13 ]
  [ "$(gitlab_error_class 1 'glab: 502 Bad Gateway (HTTP 502)')" = 14 ]
  [ "$(gitlab_error_class 1 'glab: 400 Bad Request (HTTP 400)')" = 15 ]
}

@test "error class: fake glab HTTP error text" {
  [ "$(gitlab_error_class 1 $'HTTP 403 Forbidden\n{"message":"403 Forbidden"}')" = 12 ]
  [ "$(gitlab_error_class 1 'HTTP 503 Service Unavailable')" = 14 ]
}

@test "error class: network failures and time limit" {
  [ "$(gitlab_error_class 1 'Get "https://nonexistent-host.invalid/api/v4/user": dial tcp: lookup nonexistent-host.invalid: no such host.')" = 10 ]
  [ "$(gitlab_error_class 1 'dial tcp 1.2.3.4:443: connect: connection refused')" = 10 ]
  [ "$(gitlab_error_class 1 'tls: failed to verify certificate: x509: certificate has expired')" = 10 ]
  [ "$(gitlab_error_class 124 '')" = 10 ]
  [ "$(gitlab_error_class 1 'something unknown')" = 15 ]
}

@test "gitlab_current_user returns id, username, name only" {
  run gitlab_current_user
  [ "$status" -eq 0 ]
  [ "$output" = '{"id":77,"username":"dev-a","name":"Dev A"}' ]
}

@test "gitlab_api maps faults to exit codes without output" {
  local spec
  for spec in "401:11" "403:12" "404:12" "429:13" "503:14" "offline:10" "timeout:10"; do
    : > "$FAKE_GLAB_DIR/faults.tsv"
    fl_fault GET '^user$' "${spec%%:*}"
    run --separate-stderr gitlab_api GET user
    [ "$status" -eq "${spec##*:}" ]
    [ -z "$output" ]
  done
}

@test "gitlab_api passes a time limit as exit 10" {
  fl_fault GET '^user$' timeout
  run --separate-stderr gitlab_api GET user
  [ "$status" -eq 10 ]
}

@test "gitlab_get_all reads pages until a short page" {
  bulk_notes 101 1 250
  run gitlab_get_all "projects/101/issues/1/discussions"
  [ "$status" -eq 0 ]
  [ "$(jq length <<<"$output")" -eq 250 ]
  [ "$(jq -r '.[0].id, .[249].id' <<<"$output" | tr '\n' ' ')" = "5000 5249 " ]
  [ "$(fl_requests | grep -c 'discussions?per_page=100&page=')" -eq 3 ]
}

@test "gitlab_get_all reads one more page when a page has exactly 100 items" {
  bulk_notes 101 1 100
  run gitlab_get_all "projects/101/issues/1/discussions"
  [ "$status" -eq 0 ]
  [ "$(jq length <<<"$output")" -eq 100 ]
  [ "$(fl_requests | grep -c 'discussions?per_page=100&page=')" -eq 2 ]
}

@test "gitlab_get_all appends paging to a path with a query" {
  run gitlab_get_all "groups/sandbox%2Fservices/issues?state=opened"
  [ "$status" -eq 0 ]
  [ "$(fl_requests | tail -1)" = "GET groups/sandbox%2Fservices/issues?state=opened&per_page=100&page=1" ]
}

@test "gitlab_get_all gives no partial output when a later page fails" {
  bulk_notes 101 1 250
  fl_fault GET 'discussions$' 503 -1
  run --separate-stderr gitlab_get_all "projects/101/issues/1/discussions"
  [ "$status" -eq 14 ]
  [ -z "$output" ]
}

@test "gitlab_get_all failure on page two is class 14, no output" {
  bulk_notes 101 1 250
  : > "$FAKE_GLAB_DIR/faults.tsv"
  fl_fault GET 'discussions' 503 -1
  run --separate-stderr gitlab_discussions 101 1
  [ "$status" -eq 14 ]
  [ -z "$output" ]
}

@test "gitlab_group_projects returns the projects of the group" {
  run gitlab_group_projects sandbox/services
  [ "$status" -eq 0 ]
  [ "$(jq -r 'map(.name) | sort | join(",")' <<<"$output")" = "frontend,inventory-service,user-service" ]
  [[ $(fl_requests | tail -1) == *"include_subgroups=true&with_shared=false&archived=false"* ]]
}

@test "gitlab_project finds a project by encoded path and by id" {
  run gitlab_project sandbox/services/user-service
  [ "$(jq -r .id <<<"$output")" -eq 101 ]
  run gitlab_project 102
  [ "$(jq -r .name <<<"$output")" = frontend ]
}

@test "gitlab_project on an unknown project is exit 12" {
  run --separate-stderr gitlab_project sandbox/services/nothing
  [ "$status" -eq 12 ]
}

@test "gitlab_project_issues and gitlab_group_issues list open issues" {
  fl_issue_update 101 3 '.state = "closed"'
  run gitlab_project_issues 101
  [ "$(jq length <<<"$output")" -eq 2 ]
  run gitlab_group_issues sandbox/services
  [ "$(jq length <<<"$output")" -eq 8 ]
}

@test "gitlab_issue reads one issue" {
  run gitlab_issue 102 2
  [ "$(jq -r .title <<<"$output")" = "Issue 2" ]
}

@test "gitlab_note_create keeps quotes, newlines and unicode in the body" {
  printf '<!-- intent -->\n```yaml\na: "b"\n```\nzażółć\n' > "$BATS_TEST_TMPDIR/body"
  run gitlab_note_create 101 1 "$BATS_TEST_TMPDIR/body"
  [ "$status" -eq 0 ]
  [ "$(jq -r .id <<<"$output")" -ge 1000 ]
  run gitlab_notes 101 1
  [ "$(jq length <<<"$output")" -eq 1 ]
  [ "$(jq -r '.[0].body' <<<"$output")" = "$(cat "$BATS_TEST_TMPDIR/body")" ]
}

@test "gitlab_note_update changes the body" {
  printf 'one\n' > "$BATS_TEST_TMPDIR/b1"
  printf 'two\n' > "$BATS_TEST_TMPDIR/b2"
  local id
  id=$(gitlab_note_create 101 1 "$BATS_TEST_TMPDIR/b1" | jq -r .id)
  run gitlab_note_update 101 1 "$id" "$BATS_TEST_TMPDIR/b2"
  [ "$status" -eq 0 ]
  [ "$(gitlab_notes 101 1 | jq -r '.[0].body')" = "two" ]
}

@test "gitlab_note_update of another user's note is exit 12" {
  printf 'one\n' > "$BATS_TEST_TMPDIR/b1"
  local id
  id=$(fl_note 101 1 "$BATS_TEST_TMPDIR/b1" 78 | jq -r .id)
  run --separate-stderr gitlab_note_update 101 1 "$id" "$BATS_TEST_TMPDIR/b1"
  [ "$status" -eq 12 ]
}

@test "discussion create, reply and read" {
  printf 'root\n' > "$BATS_TEST_TMPDIR/b1"
  printf 'reply\n' > "$BATS_TEST_TMPDIR/b2"
  local did
  did=$(gitlab_discussion_create 101 1 "$BATS_TEST_TMPDIR/b1" | jq -r .id)
  run gitlab_discussion_note_create 101 1 "$did" "$BATS_TEST_TMPDIR/b2"
  [ "$status" -eq 0 ]
  run gitlab_discussion 101 1 "$did"
  [ "$(jq -r '.notes | map(.body) | join(",")' <<<"$output")" = "root,reply" ]
  run gitlab_discussions 101 1
  [ "$(jq length <<<"$output")" -eq 1 ]
}

@test "gitlab_notes_since returns notes at or after the cursor and stops on the first page with an older note" {
  bulk_notes 101 1 250
  run gitlab_notes_since 101 1 "$(jq -rn '1795773600 + 230 | strftime("%Y-%m-%dT%H:%M:%S.000Z")')"
  [ "$status" -eq 0 ]
  [ "$(jq length <<<"$output")" -eq 20 ]
  [ "$(jq -r '.[0].id' <<<"$output")" -eq 5249 ]
  [ "$(fl_requests | grep -c 'notes?sort=desc')" -eq 1 ]
}

@test "gitlab_notes_since reads further pages while every note is newer" {
  bulk_notes 101 1 250
  run gitlab_notes_since 101 1 "2026-11-27T09:00:00.000Z"
  [ "$(jq length <<<"$output")" -eq 250 ]
  [ "$(fl_requests | grep -c 'notes?sort=desc')" -eq 3 ]
}

@test "gitlab_notes_since includes a note with exactly the cursor time" {
  bulk_notes 101 1 5
  run gitlab_notes_since 101 1 "2026-11-27T10:00:02.000Z"
  [ "$(jq length <<<"$output")" -eq 3 ]
}

@test "gitlab_notes_last_edited maps edited, unedited and leaves out unknown notes" {
  printf 'a\n' > "$BATS_TEST_TMPDIR/b1"
  printf 'b\n' > "$BATS_TEST_TMPDIR/b2"
  local n1 n2
  n1=$(gitlab_note_create 101 1 "$BATS_TEST_TMPDIR/b1" | jq -r .id)
  n2=$(gitlab_note_create 101 1 "$BATS_TEST_TMPDIR/b1" | jq -r .id)
  gitlab_note_update 101 1 "$n2" "$BATS_TEST_TMPDIR/b2" >/dev/null
  run gitlab_notes_last_edited "$n1" "$n2" 999999
  [ "$status" -eq 0 ]
  [ "$(jq -c --arg a "$n1" 'has($a)' <<<"$output")" = true ]
  [ "$(jq -r --arg a "$n1" '.[$a].last_edited_by' <<<"$output")" = null ]
  [ "$(jq -r --arg b "$n2" '.[$b].last_edited_by != null' <<<"$output")" = true ]
}

@test "gitlab_notes_last_edited leaves out a note that GitLab returns as null" {
  gitlab_run() {
    printf '{"data":{"n1":null,"n2":{"lastEditedBy":null},"n3":{"lastEditedBy":{"username":"dev-a"}},"n4":{"lastEditedBy":{"username":null}}}}\n'
  }
  run gitlab_notes_last_edited 1 2 3 4
  [ "$status" -eq 0 ]
  [ "$output" = '{"2":{"last_edited_by":null},"3":{"last_edited_by":"dev-a"},"4":{"last_edited_by":""}}' ]
}

@test "gitlab_notes_last_edited fails on a response without data" {
  gitlab_run() {
    printf '{"errors":[{"message":"boom"}]}\n'
  }
  run gitlab_notes_last_edited 1
  [ "$status" -eq 15 ]
}

@test "gitlab_notes_last_edited sends 50 ids per request" {
  run gitlab_notes_last_edited $(seq 1 120)
  [ "$status" -eq 0 ]
  [ "$(fl_requests | grep -c graphql)" -eq 3 ]
}

@test "gitlab_notes_last_edited with no ids makes no request" {
  run gitlab_notes_last_edited
  [ "$output" = "{}" ]
  [ "$(fl_requests | grep -c graphql)" -eq 0 ]
}

@test "gitlab_notes_last_edited rejects a non-numeric id" {
  run --separate-stderr gitlab_notes_last_edited "1; drop"
  [ "$status" -eq 15 ]
}

@test "gitlab_branch_mrs lists merge requests of a source branch with state=all" {
  printf '[{"iid":1,"source_branch":"1-x","state":"merged"},{"iid":2,"source_branch":"2-y","state":"opened"}]\n' > "$FAKE_GLAB_DIR/mrs/101.json"
  run gitlab_branch_mrs 101 1-x
  [ "$status" -eq 0 ]
  [ "$(jq length <<<"$output")" -eq 1 ]
  [[ $(fl_requests | tail -1) == *"source_branch=1-x&state=all"* ]]
}

@test "gitlab_urlencode encodes slashes and spaces" {
  [ "$(gitlab_urlencode 'a/b c')" = "a%2Fb%20c" ]
}

counting_glab() {
  cat > "$BATS_TEST_TMPDIR/counting-glab" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$BATS_TEST_TMPDIR/calls.log"
exec "$REPO_ROOT/tests/fakes/glab" "\$@"
SH
  chmod +x "$BATS_TEST_TMPDIR/counting-glab"
  export DECROSSING_GLAB="$BATS_TEST_TMPDIR/counting-glab"
  : > "$BATS_TEST_TMPDIR/calls.log"
}

call_count() {
  grep -c -- "$1" "$BATS_TEST_TMPDIR/calls.log" || true
}

@test "request cache: without gitlab_cache_enter every GET reaches glab" {
  counting_glab
  gitlab_issue 101 1 >/dev/null
  gitlab_issue 101 1 >/dev/null
  [ "$(call_count 'projects/101/issues/1')" -eq 2 ]
}

@test "request cache: a repeated GET inside the cache is one glab call and returns the same body" {
  counting_glab
  gitlab_cache_enter
  a=$(gitlab_issue 101 1)
  b=$(gitlab_issue 101 1)
  gitlab_cache_leave
  [ "$a" = "$b" ]
  [ -n "$a" ]
  [ "$(call_count 'projects/101/issues/1')" -eq 1 ]
}

@test "request cache: a prefetch and a following read share one call" {
  counting_glab
  gitlab_cache_enter
  gitlab_prefetch gitlab_issue 101 1
  gitlab_issue 101 1 >/dev/null
  gitlab_cache_leave
  [ "$(call_count 'projects/101/issues/1')" -eq 1 ]
}

@test "request cache: a write to an issue drops the cached reads of that issue only" {
  counting_glab
  printf 'hello\n' > "$BATS_TEST_TMPDIR/body"
  gitlab_cache_enter
  gitlab_notes 101 1 >/dev/null
  gitlab_notes 102 1 >/dev/null
  gitlab_current_user >/dev/null
  gitlab_note_create 101 1 "$BATS_TEST_TMPDIR/body" >/dev/null
  gitlab_notes 101 1 >/dev/null
  gitlab_notes 102 1 >/dev/null
  gitlab_current_user >/dev/null
  gitlab_cache_leave
  [ "$(call_count 'projects/101/issues/1/notes?sort')" -eq 2 ]
  [ "$(call_count 'projects/102/issues/1/notes?sort')" -eq 1 ]
  [ "$(call_count 'api -X GET user')" -eq 1 ]
}

@test "request cache: invalidating issue 1 keeps the entries of issue 10 of the same project" {
  gitlab_cache_enter
  printf 'projects/101/issues/10/notes?sort=asc' > "$DX_REQ_CACHE/a.key"
  printf 'x' > "$DX_REQ_CACHE/a.out"
  printf 'projects/101/issues/1/notes?sort=asc' > "$DX_REQ_CACHE/b.key"
  printf 'x' > "$DX_REQ_CACHE/b.out"
  printf 'projects/101/issues/1' > "$DX_REQ_CACHE/c.key"
  printf 'x' > "$DX_REQ_CACHE/c.out"
  gitlab_cache_invalidate 'projects/101/issues/1/notes'
  [ -f "$DX_REQ_CACHE/a.out" ]
  [ ! -f "$DX_REQ_CACHE/b.out" ]
  [ ! -f "$DX_REQ_CACHE/c.out" ]
  gitlab_cache_leave
}

@test "request cache: a failed GET is not cached" {
  counting_glab
  gitlab_cache_enter
  run gitlab_issue 101 999
  [ "$status" -ne 0 ]
  run gitlab_issue 101 999
  [ "$status" -ne 0 ]
  gitlab_cache_leave
  [ "$(call_count 'projects/101/issues/999')" -eq 2 ]
}

@test "request cache: DX_NO_CACHE bypasses the cache and gitlab_cache_leave removes the directory" {
  counting_glab
  gitlab_cache_enter
  dir=$DX_REQ_CACHE
  gitlab_issue 101 1 >/dev/null
  DX_NO_CACHE=1 gitlab_issue 101 1 >/dev/null
  [ -d "$dir" ]
  gitlab_cache_leave
  [ ! -d "$dir" ]
  [ "$(call_count 'projects/101/issues/1')" -eq 2 ]
}

@test "G2 a cache entry that cannot be read is fetched again and never returns an empty body" {
  counting_glab
  gitlab_cache_enter
  local f
  f=$(gitlab_cache_file 'projects/101/issues/1')
  printf 'projects/101/issues/1' > "$f.key"
  printf '' > "$f.out"
  chmod 000 "$f.out"
  run gitlab_issue 101 1
  chmod 644 "$f.out"
  gitlab_cache_leave
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  [ "$(call_count 'projects/101/issues/1')" -eq 1 ]
}

@test "G3 gitlab_prefetch_wait waits for prefetch jobs and empties the list" {
  gitlab_cache_enter
  slow() { sleep 0.5; : > "$BATS_TEST_TMPDIR/slow.done"; }
  gitlab_prefetch slow
  gitlab_prefetch_wait
  [ -f "$BATS_TEST_TMPDIR/slow.done" ]
  [ "${#DX_PREFETCH_PIDS[@]}" -eq 0 ]
  gitlab_cache_leave
}
