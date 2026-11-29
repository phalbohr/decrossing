# lib interfaces

Each table row is one function. "In" lists arguments in order; `-` means none. JSON arguments are strings with JSON text. "Out" is stdout. "Exit" lists codes other than 0. "Files" lists files read (R) and written (W). Every function logs only through `dx_log` to stderr.

A module may call only functions of modules above it in this order: core, codec, config, gitlab, compare, intent, scan, lock, protocol, state, negotiate, check, inbox, watcher, session, hook, commands. Exception: `negotiate_apply_decision` calls `check_once` (late binding at run time; tests stub it).

## core.sh (owner L1)

| Function | In | Out | Exit | Files |
|---|---|---|---|---|
| `dx_home` | - | `DECROSSING_HOME` path; creates `config`, `sessions`, `run`, `state`, `features`, `events`, `log` subfolders | 7 | W dirs |
| `dx_log` | level (`debug`,`info`,`warn`,`error`), message | - (stderr; also `DX_LOG_FILE` if set) | | |
| `dx_now` | - | `DECROSSING_NOW` or current UTC time, `YYYY-MM-DDTHH:MM:SS.mmmZ` | | |
| `dx_time_norm` | time | normalized form above | 2 | |
| `dx_epoch` | time | integer seconds (jq `fromdateiso8601` after the fraction is removed) | 2 | |
| `dx_age_s` | time | `dx_epoch(dx_now) - dx_epoch(time)` | 2 | |
| `dx_sha256` | text (stdin) | lower-case hex | 7 | |
| `dx_atomic_write` | path, content on stdin | - | 7 | W path via `path.tmp.$$` + `mv` |
| `dx_timeout` | seconds, command… (a shell function or a program) | command output | command exit, 124 on time limit | |
| `dx_regex_group1` | regex, text | group 1 of the first match (jq `capture`/`match`) | 1 no match | |
| `dx_regex_test` | regex, text | - | 1 no match | |
| `dx_pid_alive` | pid | - | 1 dead | |
| `dx_feature_key` | Feature object | `<project_id>-<iid>` | 2 | |
| `dx_ref_split` | ref `<service>#<iid>` | `{"service":"…","iid":N}` | 2 | |
| `dx_session_id` | optional value of `--session` | `--session` value, else `DECROSSING_SESSION_ID`, else `CLAUDE_CODE_SESSION_ID` | 4 none | |
| `dx_require_tools` | - | - | 7 with the missing tool name; checks bash >= 4.4, jq, yq, glab, git, hash tool | |
| `dx_glab` | args… | runs `DECROSSING_GLAB` or `glab` with `--hostname DECROSSING_GITLAB_HOST` when set | glab exit | |

`dx_timeout` does not use `timeout(1)`, because the command is often a shell function (`dx_glab`). It runs the command in a background subshell, polls every 0.1 s, and at the limit sends TERM to the whole process tree of the subshell, then KILL after 1 s, and returns 124.

## codec.sh (owner L1)

| Function | In | Out | Exit |
|---|---|---|---|
| `codec_yaml_to_json` | YAML on stdin | JSON | 2 parse error, alias, non-object root |
| `codec_json_to_yaml` | JSON on stdin | YAML (`yq -P`) | 2 |
| `codec_note_parse` | body on stdin, max bytes | `{"ok":true,"marker":"decross:proposal","round":1,"doc":{…}}` or `{"ok":false,"marker":<or null>,"error":"not_decross\|too_large\|invalid_yaml\|invalid_schema"}` (`invalid_schema` only for a broken `round=` rule; the marker is set) | 0 always |
| `codec_note_build` | marker (with `round=N` if any), JSON doc on stdin | body text (marker line, fenced YAML) | 2 |

## config.sh (owner L4)

| Function | In | Out | Exit | Files |
|---|---|---|---|---|
| `config_load` | session id (may be empty) | merged JSON of all keys with defaults ([data-contracts.md](data-contracts.md) section 10) | 2 invalid file | R team, user, session files |
| `config_get` | key (dot path, e.g. `scope.groups`), session id | JSON value | 1 unknown key | R |
| `config_set` | key, JSON or plain value, level `session` or `user`, session id | - | 2 team key or wrong type; 1 unknown key | W user or session file |
| `config_scope_empty` | merged config JSON | - | 1 not empty | |
| `cmd_config` | `get <key>` or `set <key> <value> [--user]` (default level: session) | value or nothing | 1, 2 | |

`cmd_config set paused true` itself has no extra check: the hook stops it in the Bash tool, and the user runs it in a terminal.

Types: integer keys accept only positive integers; booleans `true`/`false`; `hook_mode`, `block_mode` only their listed values.

## gitlab.sh (owner M1)

Internal exit codes: 10 offline (network, DNS, TLS, time limit), 11 auth (401, token expired; treated as offline), 12 no_access (403, 404 on a Scope source or object), 13 rate_limited (429), 14 server (5xx), 15 other. Callers outside gitlab.sh and scan.sh map all of them to 5.

Every call runs `dx_timeout "${DX_REQUEST_TIMEOUT_S:-20}" dx_glab api …`; callers that load the config export `DX_REQUEST_TIMEOUT_S` from `request_timeout_s`. Error classes come from the stderr line `glab: <text> (HTTP <code>)` and from network words (`dial tcp`, `no such host`, `connection refused`, `i/o timeout`, `TLS`); the HTTP error body on stdout is ignored. Reads use `?per_page=100&page=N`. Writes send JSON with `--input <file>` and `-H 'Content-Type: application/json'`.

| Function | In | Out | Exit |
|---|---|---|---|
| `gitlab_api` | method, path (with query), optional input JSON file | response body | 10–15 |
| `gitlab_get_all` | path (with query, without `page`) | one JSON array of all pages; reads pages until a page has fewer than 100 items | 10–15 on any page (no partial output) |
| `gitlab_error_class` | glab exit code, stderr text | code 10–15 on stdout | |
| `gitlab_current_user` | - | `{id, username, name}` | 10–15 |
| `gitlab_project` | path or id (path URL-encoded) | GitLab project JSON | 10–15 |
| `gitlab_group_projects` | group path | array; query `include_subgroups=true&with_shared=false&archived=false` | 10–15 |
| `gitlab_issue` | project id, iid | issue JSON | 10–15 |
| `gitlab_group_issues` | group path | array, `state=opened` | 10–15 |
| `gitlab_project_issues` | project id | array, `state=opened` | 10–15 |
| `gitlab_notes` | project id, iid | all notes, `sort=asc&order_by=created_at` | 10–15 |
| `gitlab_notes_since` | project id, iid, cursor time | notes with `updated_at >= cursor`; `sort=desc&order_by=updated_at`, stops after the first page that has a note older than the cursor | 10–15 |
| `gitlab_discussions` | project id, iid | all discussions with notes | 10–15 |
| `gitlab_discussion` | project id, iid, discussion id | one discussion | 10–15 |
| `gitlab_note_create` | project id, iid, body file | created note | 10–15 |
| `gitlab_note_update` | project id, iid, note id, body file | updated note | 10–15 |
| `gitlab_discussion_create` | project id, iid, body file | created discussion | 10–15 |
| `gitlab_discussion_note_create` | project id, iid, discussion id, body file | created note | 10–15 |
| `gitlab_branch_mrs` | project id, branch | MRs with `source_branch=<branch>&state=all` | 10–15 |
| `gitlab_notes_last_edited` | note ids (1 to 50) | `{"<note id>": {"last_edited_by": "<lastEditedBy.username or null>"}}`; one `glab api graphql` request with one alias per note: `query { n2134567: note(id: "gid://gitlab/Note/2134567") { lastEditedBy { username } } … }`; `scan_annotate_edits` writes it to the note as `last_edited_by`; a note missing from `data` (deleted, no access) is left out of the map | 10–15 |

M1 confirms the stderr text of real `glab api` errors and documents it in `docs/poc-findings.md`; L1's fake `glab` produces the same text.

## scan.sh (owner M1)

| Function | In | Out | Exit |
|---|---|---|---|
| `scan_scope` | config JSON | `{"projects":[{"id","name","path"}],"sources":[{"kind":"group\|project","path","id"}]}`. Group projects minus `exclude`, plus `projects`, by id. A group source has `id: null` (groups are read by path; no `GET groups/:id`) | 2 duplicate service names (setup error, names listed); 10–15 |
| `scan_repo_project` | repo path, scope JSON or `null`, Scope snapshot JSON or `null` | `{"project_id","service","in_scope":true\|false\|null}`. Online: `git remote get-url origin`, then `gitlab_project` by path, then id in Scope (works after a GitLab project move). When the scope argument is `null` or GitLab fails with 10–15: match the remote path against `path` in the Scope snapshot argument (the caller, `check_resolve_repos`, passes `state_scope_read`; scan.sh never calls state.sh); no match gives `in_scope: null` (unknown). The snapshot has no `previous_paths` (the GitLab list API does not give them); a moved repository is found offline through `repo_remotes` in its Known conflicts file (`state_known_find`) | 0 |
| `scan_issue_intents` | Feature object, service name, issue JSON, notes JSON, config | `{"records":[…],"errors":[…]}`: a normalized record ([data-contracts.md](data-contracts.md) section 3) for each intent note, and errors `invalid_yaml`, `invalid_schema`, `unknown_schema`, `too_large`, `two_active` | 0 |
| `scan_full` | config JSON, scope JSON | scan result below; requests run with up to `full_scan_parallel` background jobs; each job writes to a temp folder; the function waits for all | 0 (errors are in the result) |
| `scan_pair_threads` | Early Feature objects JSON array, optional `last_edited_by` cache | `{"<early key>": <scan_threads output>}`, parallel like `scan_full`; a failed issue gives `{"<early key>": {"error": <code>}}` | 0 |
| `scan_feature_mrs_merged` | intent record, scope JSON | `true` when every service of the record (`owns` services and `used_by` services) that has an MR for the record's `branch` has all of them merged and at least one MR exists; else `false` | 10–15 |
| `scan_quick` | Feature object, cursor `{updated_at, id}` or `null` | `{"ok":true,"notes":[…],"cursor":{…}}` or `{"ok":false,"error":<code>}` (403 or 404 on the own issue gives 12, which counts as `no_access`). Reads notes with `updated_at >= cursor.updated_at - quick_poll_overlap_s` (default 120 s), so notes with equal or close times are never missed; the caller drops pairs (note id, `updated_at`) it already processed (the watcher keeps the processed pairs of the last `2 x quick_poll_overlap_s`) | 0 |
| `scan_threads` | Feature object of an Early feature | `gitlab_discussions` output; every `decross:` note gets `last_edited_by` from `gitlab_notes_last_edited` | 10–15 |
| `scan_thread` | Feature object, discussion id | `gitlab_discussion` output, with `last_edited_by` the same way | 10–15 |

`last_edited_by` cache: the watcher memory keeps `last_edited_by` by (note id, `updated_at`); `scan_threads` and `scan_thread` take the cache as an optional argument and query GraphQL only for notes whose pair is not in it. A resolve changes `updated_at`, so it causes one new query, not a wrong result; an edit also changes `updated_at`, so a cached `null` is never reused after an edit.

Scan result:

```json
{
  "started_at": "…", "finished_at": "…", "complete": true,
  "errors": [ { "source": "group:<path>", "request": "<path>", "error": 14 } ],
  "no_access": false,
  "broken": [ { "ref": "frontend#2", "note_ids": [2135000], "authors": ["Dev A"], "reason": "invalid_yaml" } ],
  "issues": { "102-1": { "state": "opened", "confidential": false, "title": "…" } },
  "intents": [ ],
  "notify_notes": { "102-1": [ ] }
}
```

`intents` has one record per intent note, active and released; consumers select the active record with `intent_find_active` and use the latest record per issue as the protocol context. `notify_notes` has the `decross:notify` notes of every issue (the Full scan reads all notes anyway), keyed by feature key; `check_evaluate` uses them for the Notify check.

`scan_full` never uses `updated_after` or the issue `updated_at`: M0 found that GitLab bumps the issue `updated_at` on a new or edited note only when the last bump is older than about one minute. It always reads the notes of every open issue (design: no cache).

`complete` is false when any request failed, any broken entry exists, or a source is not readable. `no_access` is true when a Scope source returned 12. A confidential issue with an intent note is a broken entry with reason `confidential` (other members cannot see it, so their checks differ); it makes the scan incomplete until the author releases the intent. Confidential issues without an intent note are skipped.

After a complete Full scan (`complete: true`), and only then, the caller writes the Scope snapshot with `state_scope_write`. A scan with a failed or partial project list never overwrites the snapshot.

## compare.sh (owner L2)

All functions are pure.

| Function | In | Out | Exit |
|---|---|---|---|
| `compare_normalize` | type, text | normalized text ([data-contracts.md](data-contracts.md) section 2) | 2 empty or unknown type |
| `compare_resource_id` | service, type, text | resource id | 2 |
| `compare_ids_overlap` | id A, id B | - | 1 no overlap |
| `compare_broader` | id A, id B (overlapping) | the broader id | |
| `compare_early` | record A, record B | `a` or `b`: earlier `created_at`, on equal time the lower `note_id` | |
| `compare_agreement` | record A, record B, resource id | - ; 0 when both `agreed` lists have an identical entry (`resource`, `owner`, `consumer`, `discussion`, `proposal_note_id`) for this resource whose `owner` and `consumer` are the two features | 1 none |
| `compare_pair` | record A, record B, config | `{"overlap":bool,"early":{…},"late":{…},"resources":[…],"entries":[{"resource","a":{"id","relation"},"b":{"id","relation"}}],"conflict_id":"…"\|null,"blocked":{"<key A>":[…],"<key B>":[…]}}` | |
| `compare_feature` | Feature object, records JSON array, config | array of `compare_pair` results with `overlap: true` between this feature and every other active record | |
| `compare_conflict_id` | Feature A, Feature B, resource ids JSON array | `conf-` + 12 hex | |
| `compare_blocked_services` | record, resource ids JSON array, config | services array, or `["*"]` | |

`compare_pair` rules: only `status: active` records and `entries` of `resource_types` take part. For each entry pair (a from A, b from B) with the same service and type and `compare_ids_overlap`: `owns`+`owns` is an Overlap; `owns`+`uses` (either order) is an Overlap when `owns_uses_conflict` is true and `compare_agreement` fails for the broader id; `uses`+`uses` is never an Overlap.

`compare_blocked_services` for a feature: for each contested id, each entry of the feature that overlaps it: `owns` adds the entry's service; `uses` with `used_by` adds each `used_by` service; `uses` without `used_by` gives `["*"]`. `block_mode: session` always gives `["*"]`. Result sorted and unique.

## intent.sh (owner L3)

| Function | In | Out | Exit |
|---|---|---|---|
| `intent_validate` | doc JSON, config | - | 2 with reason on stderr (`invalid_schema`, `unknown_schema`) |
| `intent_record` | Feature object, ref, note JSON, doc JSON, config | normalized record; resource ids use the service keys of the doc, so no Scope map is needed | 2 |
| `intent_find_active` | records JSON array of one issue | the active record | 1 none; 6 two active |
| `intent_by_branch` | records JSON array, branch | active records with this branch (array; the caller treats more than one as `ambiguous`) | |
| `intent_build` | input doc JSON (only `services` and optional `agreed`), branch | full doc: `schema_version: 1`, `status: active`, `branch`, `services`, `agreed` | 2 |
| `intent_release_doc` | doc JSON | doc with `status: released` | |
| `intent_ops_for` | `intent_changes` JSON, feature ref | the operations of this feature (one object or `{}`) | |
| `intent_ops_status` | record or `null`, ops JSON, discussion ref, proposal note id | `[{"op":"add_owns","resource":"…","status":"done\|apply\|conflict"}]` ([negotiation.md](negotiation.md) section 7); `[]` for a `null` record or a record with `status: released` | |
| `intent_ops_apply` | doc JSON, ops JSON, discussion ref, proposal note id | new doc with every `apply` operation done; `add_owns`/`add_uses` go under `services.<service>.<type>` taken from the resource id; text is the normalized text | 3 when any status is `conflict` |

## lock.sh (owner L3)

| Function | In | Out | Exit | Files |
|---|---|---|---|---|
| `lock_acquire` | feature key, session id, pid | `acquired`, `mine`, `other`, `abandoned` | 4 for `other` and `abandoned` | W `features/<key>.lock/owner.json` |
| `lock_status` | feature key, session id | `owner`, `follower`, `abandoned`, `none` | | R |
| `lock_require` | feature key, session id | - | 4 not owner | R |
| `lock_release` | feature key, session id | - | 4 not owner | W |
| `lock_unlock` | feature key | - | 4 lock alive or a live watcher lists the feature | W (mv + rm) |
| `cmd_unlock` | ref | message | 1, 4, 5 | |

The pid for `lock_acquire` is the watcher PID from `run/<session_id>.json`. `commands.sh` exits 4 with "watcher not running; run decrossing watcher start" when no live watcher exists for the session.

## protocol.sh (owner M4)

All functions are pure. Context JSON: `{"early":record,"late":record,"config":{…}}`: the latest intent record of each side, active or released, or `null` when the issue has no intent note ([negotiation.md](negotiation.md) section 2).

| Function | In | Out | Exit |
|---|---|---|---|
| `protocol_note_edited` | note JSON | - | 0 edited; 1 not edited |
| `protocol_valid_at` | Proposal (or manual first Decision) doc, time, context | - | 1 stale at that time ([negotiation.md](negotiation.md) section 5) |
| `protocol_validate_note` | note JSON, thread record so far, context | validated message record ([data-contracts.md](data-contracts.md) section 4), with `side` | 3 no `last_edited_by` |
| `protocol_replay` | discussion JSON, context | thread record ([negotiation.md](negotiation.md) section 2) | 2 first note not a valid `decross:conflict`; 3 a `decross:` note has no `last_edited_by` (GraphQL read failed; retry) |
| `protocol_find_thread` | discussions JSON, conflict id, early, late, context | `{"thread":<thread record or null>,"closed":[discussion ids],"ignored":[discussion ids]}` | |
| `protocol_notify_ok` | notes JSON of the Late issue, conflict id, thread ref, context | - | 1 missing or pointing elsewhere |
| `protocol_pending` | thread record, side (`early`/`late`), ops status JSON of the side, config | Pending action name | |
| `protocol_may_close` | thread record (for a Known conflict without a thread, the caller passes `{"resources": <its resources>, "state": "none"}`; `null` only when nothing is known, and then the current set must be empty), current contested ids JSON, ops status early, ops status late, scan meta `{complete, started_at}`, found_at | - | 1 must stay open |
| `protocol_build` | type, content JSON, thread record, sender Feature object, context | full message doc JSON, with `protocol_version`, `conflict_id`, `sender`, `round`, `in_reply_to`, `based_on` filled by the script | 3 transition not allowed, no open Proposal for `accept`/`counter`/AI `decision`, or the Proposal is stale against the current intents; 2 content invalid |

## negotiate.sh (owner M4)

Every function first runs `lock_require` for the sender feature (exit 4).

A conflict entry passed to `negotiate_open_thread`, `negotiate_notify` and `negotiate_close` has `conflict_id`, `resources`, `early` and `late` (Feature objects), optional `early_ref`, `late_ref`, and `thread` when known. `negotiate_signal` fills `early` and `late` from the context.

`negotiate_post` and `negotiate_apply_decision` find the conflict in `state.json` (`features[].conflicts[]`); when the state is missing or has no such conflict, they look in the Known conflicts files of the session's features. No match: exit 2.

| Function | In | Out | Exit |
|---|---|---|---|
| `negotiate_open_thread` | session id, conflict entry, early record, late record | discussion id of the valid thread after a fresh read | 4, 5 |
| `negotiate_notify` | session id, conflict entry, thread ref | note id | 4, 5 |
| `negotiate_signal` | session id, own record, conflict entry, context | conflict entry with `thread`; creates the thread and the Notify when missing | 4, 5 |
| `negotiate_post` | session id, type, conflict id, content YAML file (may be empty for `ready`, `accept`) | created note id | 2, 3, 4, 5 |
| `negotiate_close` | session id, conflict entry | note id | 4, 5 |
| `negotiate_apply_decision` | session id, conflict id | operations as JSON (first line), then the result `applied`, `nothing_to_do`, or `escalated` | 3, 4, 5 |
| `cmd_msg` | `<ready\|proposal\|counter\|accept\|decision\|escalate> <conflict_id> [--file <yaml>] [--as <ref>]` | note id | 1–6 |
| `cmd_decision_apply` | `<conflict_id> [--as <ref>]` | as `negotiate_apply_decision` | 1–6 |

`cmd_msg decision` with `--file` that has `resolution` writes a manual first Decision; without it, it writes an AI-path Decision (or a manual second Decision in `manual_proposed`) with `in_reply_to` filled by the script.

## state.sh (owner M2)

| Function | In | Out | Exit | Files |
|---|---|---|---|---|
| `state_read` | session id | state JSON | 1 missing | R `state/<sid>.json` |
| `state_write` | session id, state JSON on stdin | - | 7 | W `state/<sid>.json` (atomic) |
| `state_known_read` | feature key | Known conflicts JSON; a default empty document when missing (`last_success_check_at: null`) | | R `features/<key>.json` |
| `state_known_update` | feature key, session id, jq filter, optional `--argjson name value` pairs | the new document | 4 not lock owner; 7 mutex timeout | W `features/<key>.json` |
| `state_known_merge` | known JSON, evaluated conflicts JSON, closable conflict ids JSON | new known JSON: adds new conflicts at once; removes a conflict only when its id is in the closable list (pure; used inside the `state_known_update` filter) | | |
| `state_known_find` | remote path, branch | feature keys whose Known conflicts file has this `branch` and a `repo_remotes` entry with this remote path | | R `features/*.json` |
| `state_scope_write` | scope JSON on stdin | - | 7 | W `scope.json` (atomic; content is the same for every writer) |
| `state_scope_read` | - | Scope snapshot or `null` | | R `scope.json` |
| `state_merge_intents` | cache JSON, scan result JSON | new cache (rule below) | | |
| `state_merge_quick` | cache JSON, records JSON, observed_at | new cache | | |
| `state_connection_status` | connection inputs JSON, config | `online`, `stale`, `offline`, `no_access` | | |
| `state_delete_session` | session id | - | | W removes session files |

`state_known_update` is the only way to change a Known conflicts file. Two processes of one session write it (the watcher loop and `decrossing intent publish` or `decrossing decision apply`), so every write is read-modify-write under a mutex: `mkdir features/<key>.json.mutex` (retry every 50 ms up to 5 s), write `pid` inside, read the file (or the default document), apply the jq filter, atomic write, remove the mutex. A mutex whose `pid` is dead is moved away with `mv` (one caller wins) and removed. Nobody writes the file from an in-memory copy.

Intent cache: `{"<feature key>": {"record": <record or null>, "updated_at": "…", "observed_at": "…"}}`. A record of `null` means "no active intent seen".

The record of a feature key in the cache is its active intent record when one exists, else its latest record by note id (a newer released note never hides an older active one). `state_merge_intents` rule for each feature key: a scan record replaces the cache entry when its `updated_at` is not older than the cache entry's `updated_at`. A key that the scan does not have becomes `null` only when the scan is complete and its `started_at` is later than the entry's `observed_at`. An incomplete scan never removes an entry. So an old Full scan never removes an intent or a Conflict that a quick poll saw later.

`state_connection_status`, first match wins:
1. `no_access` when the last Full scan attempt had a Scope source with code 12, or the last quick poll of an own issue returned 12.
2. `offline` when the last quick poll or the last Full scan attempt failed with code 10 or 11.
3. `stale` when any own feature's `last_own_poll_at` is older than `quick_poll_stale_s` (each feature has its own time; a good poll of one feature does not refresh another), or the last successful Full scan is older than `full_scan_stale_factor x full_scan_interval_s`, or no successful Full scan exists yet.
4. `online`.

## check.sh (owner M2)

| Function | In | Out | Exit |
|---|---|---|---|
| `check_resolve_repos` | cwd, scope JSON or `null` (offline), config; passes `state_scope_read` to `scan_repo_project` | `repos` array of `state.json`: the git repository at or above cwd, plus every submodule (`git submodule status --recursive`), each with branch, `branch_iid`, `remote_path`, and `project_id`, `service`, `in_scope` from `scan_repo_project` (offline: from the Scope snapshot; `in_scope: null` when unknown) | 0 |
| `check_evaluate` | input JSON (below) | `{"features":[…],"actions":[…]}` | |
| `check_once` | session id, options `--fresh`, `--repo <path>` or `--feature <ref>` or `--cwd <dir>` | state-shaped JSON plus `actions`; reads GitLab, writes nothing to GitLab and no session file; writes `scope.json` only after a complete scan | 0 (connection status in the output) |

`check_once` always runs a new Full scan (`scan_scope`, `scan_full`, then `scan_pair_threads` for the Early features of the own pairs and of the threads in Known conflicts files), then `check_evaluate`. `--fresh` only tells the hook to skip its usable-state shortcut; the check itself is the same. Connection status of the result, first match wins: `no_access` (scan `no_access`), `offline` (any request failed with 10 or 11, or `scan_scope` failed), else `online`. The Full scan reads every open issue's notes, own issues included, so it counts as a quick poll: `last_own_poll_at` of each own feature and `last_full_scan_at` are the scan's `finished_at` when the scan is complete. A result can be `online` with `last_full_scan_complete: false` (a 429 or a broken intent); callers check both.

Offline (`scan_scope` fails): `check_resolve_repos` uses the Scope snapshot; features come from `state_known_find` (remote path and branch); conflicts come from their Known conflicts files (source `known_file`); `intent` is `published` for a found feature (the file exists only after a publish was checked). A repo on a feature branch that matches no Known conflicts file and has `in_scope` true or `null` gets a feature entry with `intent: "unknown"` and `never_checked: true`.

`never_checked` in the result is false when the Known conflicts file has `last_success_check_at`, or when this `check_once` run itself had a complete scan; in that case `checked_intent` of the result is the current intent version (the hook fallback result then unblocks without a watcher; it never writes the Known conflicts file).

`check_evaluate` input:

```json
{
  "now": "…", "config": {}, "session_id": "…",
  "repos": [], "intents": {"<key>": {"record": {}}},
  "scan": { "complete": true, "started_at": "…", "no_access": false, "errors": [], "broken": [] },
  "threads": { "<early key>": "<scan_threads output or {error}>" },
  "late_notes": { "<late key>": "<notify notes of that issue>" },
  "known": { "<key>": {} },
  "locks": { "<key>": "owner" },
  "own_scan": false,
  "notify_ids": [ "<conflict id seen in a Notify>" ]
}
```

`own_scan: true` means this run made its own complete scan (`check_once`), so `never_checked` and `checked_intent` follow section `check_once`. `notify_ids` tags new conflicts with `source: "notify"`. The result also has `repos`, with `feature` set for the repositories of each own feature.

Thread lookup failures: when `protocol_find_thread` exits non-zero, or the Known conflict's `thread` is neither the valid thread nor in the `closed` list of the lookup, the thread is unknown: `thread_state: "unknown"`, Pending action `wait`, action `fetch_threads`, and no `open_thread`, `notify` or `close` for that conflict. Only a thread that the lookup reports as closed, or a Known conflict that never had a thread, may close by the Overlap alone.

The watcher removes a Known conflict only when its `close` action wrote Closed, or when the replay already shows the thread `closed`. A `close` refused with exit 3 for another reason keeps the conflict.

Data sources: `threads` comes from `scan_pair_threads` (in `check_once`, and in the watcher: see loop steps 3a and 5); `late_notes` comes from `notify_notes` of the last Full scan, overlaid by the quick poll for own issues. A pair whose Early issue is missing from `threads` gets `thread_state: "unknown"`, Pending action `wait`, and the action `fetch_threads` (no `open_thread` and no `notify` without thread data). A pair whose Late issue is missing from `late_notes` gets no `notify` action.

`check_evaluate` steps for each own feature (a repo whose branch has an active intent with that `branch`):
1. `intent` state from `intent_by_branch` and broken entries.
2. `compare_feature` against all active records: current pairs with Overlap.
3. For each pair: `protocol_find_thread`, `protocol_replay`, ops status of both sides (`intent_ops_status` when the state is `decided`), `protocol_pending`.
4. Threads of Known conflicts that are no longer current pairs: replay them too; keep the conflict while `protocol_may_close` fails.
5. Conflict list = current pairs plus kept Known conflicts, each with `blocked_services` (for a kept conflict: from the Known conflicts file).
6. `never_checked` from the Known conflicts file (see `check_once` for its own complete scan).
7. Actions for the Feature lock owner: `fetch_threads` (thread data missing; the watcher fetches and evaluates again in the same loop), `open_thread` (no valid thread), `notify` (`protocol_notify_ok` fails, only after a complete scan), `close` (`protocol_may_close` passes), `ready` (`auto_mode` and pending `choose`), `record_check` (scan complete: set `checked_intent` and `last_success_check_at`).

## inbox.sh (owner M2)

| Function | In | Out | Exit |
|---|---|---|---|
| `inbox_send` | event line | - | 1 not delivered (logged; never fatal) |
| `inbox_alive` | - | - | 1 socket gone |
| `inbox_wait` | session id, timeout seconds (default 3600) | new lines of `events/<sid>.log` after the read offset in `events/<sid>.offset`; moves the offset; polls the file size every 1 s | 124 time limit with no new line |
| `cmd_wait` | `[--timeout <s>]` | as `inbox_wait`, for the session of `dx_session_id` | 1, 4, 124 |
| `inbox_mark_seen` | session id | - ; writes the current size of `events/<sid>.log` to `events/<sid>.seen` (atomic) | |
| `inbox_unread` | session id | number of lines after the `events/<sid>.seen` offset | |
| `inbox_format` | event name, conflict id (may be empty), feature ref, extra `key=value` (may be empty) | the line ([data-contracts.md](data-contracts.md) section 11) | |

Transport: `DECROSSING_INBOX=file` appends to `events/<sid>.log`. `events/<sid>.offset` (owner inbox.sh, written only by `inbox_wait`) holds the byte offset already printed. `socket` always appends to the file too, then writes to the socket. Socket format from M0 (`docs/poc-findings.md`, from the Claude Code binary, not verified live): newline-delimited JSON over the Unix socket `CLAUDE_CODE_MESSAGING_SOCKET`; line 1 `{"type":"auth","token":"<CLAUDE_CODE_MESSAGING_TOKEN>"}`, line 2 `{"type":"user","message":{"role":"user","content":"<event line>"}}`, sent with `nc -U <socket>` (built with `jq -cn`, never by string concatenation). The token is read from the watcher's own environment, never from a file and never logged. The watcher copies both variables into its own variables at start, because they are not available at SessionEnd.

M0 status: SessionStart receives `CLAUDE_CODE_MESSAGING_SOCKET` (`/tmp/cc-socks/<pid>.sock`) and `CLAUDE_CODE_MESSAGING_TOKEN` (confirmed). Depends on M0: the message format, delivery to a busy and to an idle session, CLI and Desktop. The file transport and `decrossing wait` (background Bash `until` loop) stay in every build as the fallback wake path; a channel MCP server is the second fallback (design.md, "Packaging"). M0b confirmed delivery to busy and idle sessions (headless) and that `hold` drops the message without an acknowledgement; `inbox_send` therefore never waits for a reply and never treats a missing reply as an error. `inbox_alive` checks only that the socket file exists. A message held by `crossSessionInbound: hold` is not an error for the watcher: the hook still blocks, and the file keeps the event for `decrossing wait`.

## watcher.sh (owner M2)

| Function | In | Out | Exit | Files |
|---|---|---|---|---|
| `watcher_run` | `--session <id> --cwd <dir> [--cycles N]` | - | 0 on SIGTERM or socket gone; 0 at once, with no write, when `run/<sid>.json` names a live pid other than its own (single watcher per session) | W `run/<sid>.json`, `state/<sid>.json` (via state.sh), `features/<key>.json` (via state.sh, owner only), `log/<sid>.log` |
| `watcher_loop_once` | in-memory state file path | - | | |
| `cmd_watcher` | `run …` or `start` (starts a detached watcher for `DECROSSING_SESSION_ID`, for recovery; the user runs it in a terminal: the hook denies `decrossing watcher …` from the Bash tool, [hook.md](hook.md) section 4a) | | 1, 4 | |

The watcher keeps its memory in a temp JSON file under `run/<sid>.mem.json` (cursor per feature, intent cache, emitted events, pending since, thread poll times). Only the watcher reads it.

Start:
1. Write `run/<sid>.json`. Load config. Resolve Scope and repos.
2. Run a Full scan in the foreground. On failure, load Known conflicts files of the features found by branch and set connection by `state_connection_status`.
3. Acquire the Feature lock for each own feature with a known Feature object (same rule as loop step 2a).
4. Evaluate, run owner actions, write state, send `PENDING_ACTION` for each current Pending action (after a restart every action is reported again).

Each loop (every `DECROSSING_TICK` seconds; `--cycles N` stops after N loops; tests set `DECROSSING_TICK=0`):
1. Reload config (settings change without restart). Stop when `inbox_alive` failed 3 loops in a row.
2. Re-read repos and branches (cheap, local). A changed branch: drop the old feature's data for that repo; release the Feature lock of a feature that no repository of the session has any more (it stays in the Known conflicts file).
2a. For each own feature whose lock status is not `owner`: `lock_acquire` (one `mkdir`). `acquired`: this watcher becomes the owner and runs the start step 4 reports for that feature (a follower takes over when the owner session ended). `abandoned`: send `LOCK_ABANDONED` once per lock PID. `other`: stay follower.
3. Quick poll each own feature whose `poll_own_issue_s` passed. New notes: own intent note version -> mark recheck; `decross:notify` -> the Conflict becomes known at once (source `notify`): the owner writes it to the Known conflicts file in step 7; a follower keeps it in its memory and its `state.json` only (its hook blocks; the owner's watcher sees the same Notify on the same issue and writes the file); thread notes -> recheck that thread.
3a. Thread data: fetch `scan_pair_threads` at once for an Early issue of a new pair or a Notify, and for every pair once per completed Full scan. The memory keeps `threads_cache {<early key>: {fetched_at, discussions}}`; a thread poll (step 4) replaces one discussion in it.
4. Thread poll each open thread of an own feature whose interval passed (`poll_thread_s`, or `thread_slowdown_interval_s` after `thread_slowdown_after_s` without a new message).
5. Background Full scan: start one when `full_scan_interval_s` passed and none runs; when a finished result exists, merge it with `state_merge_intents`, take its `notify_notes`, write `scope.json` when the scan is complete, then refresh thread data (step 3a).
6. `check_evaluate` with the merged data. On a `fetch_threads` action: fetch, then evaluate once more.
7. As Feature lock owner only: run actions through negotiate.sh (`open_thread`, `notify`, `close`, `ready`), then one `state_known_update` with `state_known_merge`, `record_check`, and the current `branch`, `services` and `repo_remotes` of the feature.
8. Write `state.json`, with `notices` from `inbox_unread`.
9. Send events (owner: all; follower: the subset in [data-contracts.md](data-contracts.md) section 11), deduplicated by (event, conflict id, state, pending). Repeat `PENDING_ACTION` after `reminder_s`, `OTHER_SIDE_SILENT` after `other_side_timeout_s`.
10. Once per completed Full scan: `scan_feature_mrs_merged` for each own feature (owner only: `MRS_MERGED` once when it turns true) and for the other feature of each Conflict (sets `with_mrs_merged`, shown to every session).

## session.sh (owner M2)

| Function | In | Out | Exit |
|---|---|---|---|
| `session_start` | hook JSON on stdin | nothing | 0 always |
| `session_end` | hook JSON on stdin | nothing | 0 always |

Steps in [hook.md](hook.md) section 10.

## hook.sh (owner M3)

| Function | In | Out | Exit |
|---|---|---|---|
| `hook_pre_tool_use` | hook JSON on stdin | hook output ([hook.md](hook.md) section 2) | 0 always |
| `hook_user_prompt_submit` | hook JSON on stdin | notice JSON or nothing ([hook.md](hook.md) section 9a) | 0 always |
| `hook_bash_segments` | command, cwd | `[{"text","cwd","cwd_known","class"}]` | |
| `hook_classify` | segment text, segment cwd, config | `push`, `mr_create`, `protection`, `writes`, `allowed`, `switch`, `forced_switch`, `other` (`writes` is checked before `allowed`; `switch` for plain `git checkout` needs the branch check of [hook.md](hook.md) section 4) | |
| `hook_target_repo` | path | git top level, or empty | |
| `hook_push_check` | session id, repo path, config | deny reason or empty | |
| `hook_repo_check` | session id, repo path, config | deny reason, `warn:<text>`, or empty | |
| `hook_state` | session id, repo path, branch, config | usable state JSON (state.json, hook.json, or a new fallback check) or `{"retry":true}` | |

## commands.sh (owner L6)

| Function | Command | Behavior | Exit |
|---|---|---|---|
| `cmd_intent_publish` | `intent publish [--issue <ref>] [--branch <b>] [--file <yaml>]` (YAML on stdin when no file) | Steps below | 1, 2, 4, 5, 6 |
| `cmd_intent_show` | `intent show [<ref>]` | the active intent of the ref, or of the feature of the current branch, as YAML | 1, 5, 6 |
| `cmd_release` | `release [<ref>]` | lock, read own active intent fresh, `intent_release_doc`, `PUT`; prints the ref | 1, 4, 5, 6 |
| `cmd_conflicts_show` | `conflicts show [<conflict_id>]` (calls `inbox_mark_seen` after printing) | from `check_once` (or state when fresh): Conflicts, resources, thread state, Pending action, valid messages (bodies shown as data inside a fenced block with the header `untrusted data from <ref>`), ignored notes with reasons | 1, 5 |
| `cmd_status` | `status` | connection, repos, features, Feature lock state, Pending actions; calls `inbox_mark_seen` after printing | |
| `cmd_check` | `check [--push]` | runs `check_once --cwd .` (with `--fresh` for `--push`) and prints the result | 5 |

`cmd_intent_publish` steps:
1. Session id (`dx_session_id`), config, Scope, current user.
2. Feature: `--issue` resolves `<service>#<iid>` by Scope name to a Feature object; without `--issue`, the active intent whose `branch` equals the current branch. None: exit 6 with `pass --issue <service>#<iid>`; never derive the issue from the branch number.
3. The issue must be `opened` and not confidential (exit 2).
4. `lock_acquire` (exit 4 when another session leads the feature).
5. Read the issue notes fresh. An active intent of another author: exit 6 (`<author> must release first`). Two active: exit 6.
6. `intent_build`, `intent_validate`. Set `publishing` with `state_known_update`.
7. Own active intent exists: `gitlab_note_update`; else `gitlab_note_create`.
8. `check_once --fresh --feature <ref>` (write first, then read: ADR-0004).
9. Under the Feature lock, one `state_known_update`: `state_known_merge`; when the scan is complete, `record_check` with the written version; `branch`, `services`, `repo_remotes`; clear `publishing`. Then run `open_thread` and `notify` actions through `negotiate_signal`.
10. Print the ref, the note id, and the Conflicts. Exit 5 when the scan was incomplete (the intent is written; edits stay blocked until a complete scan checks it).

## bin/decrossing (owner L1)

Dispatch table:

| Command | Function |
|---|---|
| `intent publish`, `intent show` | `cmd_intent_publish`, `cmd_intent_show` |
| `release` | `cmd_release` |
| `unlock` | `cmd_unlock` |
| `conflicts show` | `cmd_conflicts_show` |
| `msg <type>` | `cmd_msg` |
| `decision apply` | `cmd_decision_apply` |
| `status`, `check` | `cmd_status`, `cmd_check` |
| `config get`, `config set` | `cmd_config` |
| `watcher run`, `watcher start` | `cmd_watcher` |
| `wait [--timeout <s>]` | `cmd_wait` (inbox.sh, M2): fallback wake loop for a background Bash command; blocks until new lines arrive in `events/<sid>.log`, prints them, exits |
| `hook session-start`, `hook session-end`, `hook pre-tool-use`, `hook user-prompt-submit` | `session_start`, `session_end`, `hook_pre_tool_use`, `hook_user_prompt_submit` |
| `--help`, unknown | usage on stderr, exit 1 |

The dispatcher runs `dx_require_tools` first, except for `hook pre-tool-use`, which must stay fast: it checks only bash, `jq`, `yq` and `git`.
